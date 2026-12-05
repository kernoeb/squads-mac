import Foundation

/// One event of the Outlook calendar, as `calendar list` gives it.
struct Meeting: Identifiable, Equatable, Sendable {
    enum Response: String, Sendable {
        case organizer, accepted, tentativelyAccepted, declined, notResponded, none
    }

    let id: String
    let subject: String
    let start: Date
    let end: Date
    let allDay: Bool
    let cancelled: Bool
    let place: String?
    let organizer: String
    let response: Response
    let online: Bool
    let attendees: Int
    let preview: String

    /// Whether it is worth a reminder: something you are expected at, at a time.
    var attended: Bool { !cancelled && !allDay && response != .declined }
}

extension Meeting: Decodable {
    private struct Wire: Decodable {
        struct When: Decodable {
            let dateTime: String
            let timeZone: String?
        }
        struct Place: Decodable { let displayName: String? }
        struct Address: Decodable { let name: String? }
        struct Person: Decodable { let emailAddress: Address? }
        struct Status: Decodable { let response: String? }

        let id: String
        let subject: String?
        let bodyPreview: String?
        let start: When
        let end: When
        let isAllDay: Bool?
        let isCancelled: Bool?
        let isOnlineMeeting: Bool?
        let location: Place?
        let organizer: Person?
        let attendees: [Person]?
        let responseStatus: Status?
    }

    init(from decoder: Decoder) throws {
        let wire = try Wire(from: decoder)
        let allDay = wire.isAllDay ?? false
        guard let start = Self.date(wire.start, allDay: allDay),
              let end = Self.date(wire.end, allDay: allDay)
        else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "unreadable event time")
            )
        }
        id = wire.id
        subject = wire.subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.start = start
        self.end = end
        self.allDay = allDay
        cancelled = wire.isCancelled ?? false
        let place = wire.location?.displayName?.trimmingCharacters(in: .whitespaces) ?? ""
        self.place = place.isEmpty ? nil : place
        organizer = wire.organizer?.emailAddress?.name ?? ""
        response = wire.responseStatus?.response.flatMap(Response.init(rawValue:)) ?? .none
        online = wire.isOnlineMeeting ?? false
        attendees = wire.attendees?.count ?? 0
        preview = wire.bodyPreview ?? ""
    }

    /// Graph writes a wall-clock time and names its zone apart, with seven
    /// fractional digits. An all-day event is a date, so it is read on the
    /// local calendar: in UTC it would start the day before west of Greenwich.
    private static func date(_ when: Wire.When, allDay: Bool) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.timeZone = allDay
            ? .current
            : when.timeZone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(identifier: "UTC")
        return formatter.date(from: String(when.dateTime.prefix(19)))
    }
}

/// The calendar pane: one week of events, and the reminder before a meeting.
@MainActor
final class Agenda: ObservableObject {
    /// Midnight on the first day of the week on screen.
    @Published private(set) var week: Date
    @Published private(set) var meetings: [Meeting] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?

    /// When the week on screen was last fetched, so opening the pane again
    /// within a minute shows what is there rather than spawning a process.
    private var fetched: (week: Date, at: Date)?

    init(now: Date = Date()) {
        week = Self.weekStart(of: now)
    }

    func move(by weeks: Int) {
        turn(to: Self.calendar.date(byAdding: .day, value: 7 * weeks, to: week) ?? week)
    }

    func showToday() {
        let now = Self.weekStart(of: Date())
        guard now != week else { return }
        turn(to: now)
    }

    /// The list is emptied, so what was fetched for this week a moment ago no
    /// longer counts as being on screen.
    private func turn(to start: Date) {
        week = start
        meetings = []
        error = nil
        fetched = nil
        Task { await load() }
    }

    /// For a sign-out: the next account must not see this one's week.
    func forget() {
        meetings = []
        error = nil
        fetched = nil
    }

    /// Fetches the week on screen, unless it was fetched a moment ago.
    func load(force: Bool = false) async {
        let asked = week
        if !force, let fetched, fetched.week == asked, Date().timeIntervalSince(fetched.at) < 60 {
            return
        }
        loading = true
        defer { if asked == week { loading = false } }
        let end = Self.calendar.date(byAdding: .day, value: 7, to: asked) ?? asked
        do {
            let all = try await Self.fetch(from: asked, to: end)
            // The reader may have moved on while this was out.
            guard asked == week else { return }
            meetings = Self.within(all, from: asked, to: end)
            error = nil
            fetched = (asked, Date())
        } catch {
            guard asked == week else { return }
            self.error = error.localizedDescription
        }
    }

    /// The days of the week on screen that hold something, in order.
    var days: [(day: Date, meetings: [Meeting])] {
        Self.grouped(meetings, from: week)
    }

    // MARK: - Reminders

    /// How long before a meeting the banner comes up.
    nonisolated static let lead: TimeInterval = 5 * 60

    private var today: [Meeting] = []
    private var reminded: Set<String> = []
    private var watching: Task<Void, Never>?

    /// Checks every half minute, and reads today's calendar again every ten,
    /// which is how a meeting added during the day gets its reminder.
    func watch() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            var read = Date.distantPast
            while !Task.isCancelled {
                if Date().timeIntervalSince(read) > 10 * 60 {
                    read = Date()
                    await self?.readToday()
                }
                self?.remind()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func stopWatching() {
        watching?.cancel()
        watching = nil
        today = []
    }

    /// The next day rather than the calendar day, so a meeting just after
    /// midnight is already known when its reminder falls due.
    private func readToday() async {
        let start = Date()
        let end = start.addingTimeInterval(24 * 60 * 60)
        guard let all = try? await Self.fetch(from: start, to: end) else { return }
        today = Self.within(all, from: start, to: end)
    }

    private func remind() {
        for meeting in Self.due(today, at: Date(), reminded: reminded) {
            reminded.insert(Self.reminderKey(meeting))
            Notifier.shared.remind(meeting)
        }
    }

    /// The meetings starting within `lead` that have not had their banner yet.
    nonisolated static func due(
        _ meetings: [Meeting], at now: Date, reminded: Set<String>
    ) -> [Meeting] {
        meetings.filter { meeting in
            meeting.attended
                && meeting.start > now
                && meeting.start.timeIntervalSince(now) <= lead
                && !reminded.contains(reminderKey(meeting))
        }
    }

    /// With the start time, so a meeting moved later reminds again.
    nonisolated static func reminderKey(_ meeting: Meeting) -> String {
        "\(meeting.id)@\(meeting.start.timeIntervalSince1970)"
    }

    // MARK: - Shared

    nonisolated static var calendar: Calendar { .current }

    /// English like the rest of the window, with a 24-hour clock.
    nonisolated static func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.setLocalizedDateFormatFromTemplate(pattern)
        return formatter.string(from: date)
    }

    nonisolated static func weekStart(of date: Date) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    /// Asks for a day either side: the CLI reads its dates in a zone of its own
    /// choosing, so the edges are trimmed here on the local calendar instead.
    private static func fetch(from start: Date, to end: Date) async throws -> [Meeting] {
        let before = calendar.date(byAdding: .day, value: -1, to: start) ?? start
        return try await CLI.json([Meeting].self, [
            "calendar", "list", "--start", day(before), "--end", day(end),
        ])
    }

    private static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// What overlaps the range at all, earliest first, all-day events first.
    nonisolated static func within(_ meetings: [Meeting], from start: Date, to end: Date) -> [Meeting] {
        meetings
            .filter { $0.end > start && $0.start < end }
            .sorted { ($0.start, $0.allDay ? 0 : 1) < ($1.start, $1.allDay ? 0 : 1) }
    }

    /// Each meeting under the day it starts on, or under the first day of the
    /// range when it began earlier.
    nonisolated static func grouped(
        _ meetings: [Meeting], from first: Date
    ) -> [(day: Date, meetings: [Meeting])] {
        var days: [Date: [Meeting]] = [:]
        for meeting in meetings {
            days[calendar.startOfDay(for: max(meeting.start, first)), default: []].append(meeting)
        }
        return days.keys.sorted().map { ($0, days[$0] ?? []) }
    }
}
