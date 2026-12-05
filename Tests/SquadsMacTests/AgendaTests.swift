import Foundation
import Testing
@testable import SquadsMac

@Suite("Agenda")
struct AgendaTests {
    private func meetings() throws -> [Meeting] {
        try JSONDecoder().decode([Meeting].self, from: Data(Fixtures.text("calendar-list.json").utf8))
    }

    private func meeting(
        _ id: String = "m", start: Date, minutes: Double = 30,
        allDay: Bool = false, cancelled: Bool = false, response: Meeting.Response = .accepted
    ) -> Meeting {
        Meeting(
            id: id, subject: "Sync", start: start, end: start.addingTimeInterval(minutes * 60),
            allDay: allDay, cancelled: cancelled, place: nil, organizer: "Élise Varden",
            response: response, online: true, attendees: 2, preview: ""
        )
    }

    @Test("a timed event is read in the zone Graph names")
    func readsTimedEvent() throws {
        let first = try meetings()[0]
        #expect(first.start == ISO8601DateFormatter().date(from: "2031-03-04T09:00:00Z"))
        #expect(first.end.timeIntervalSince(first.start) == 30 * 60)
        #expect(first.subject == "Sprint review")
        #expect(first.response == .notResponded)
        #expect(first.place == "Réunion Microsoft Teams")
        #expect(first.organizer == "Élise Varden")
        #expect(first.attendees == 2)
    }

    @Test("an all-day event starts at local midnight on its own date")
    func readsAllDayEventLocally() throws {
        let away = try meetings()[1]
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour], from: away.start)
        #expect(parts.year == 2031 && parts.month == 3 && parts.day == 5 && parts.hour == 0)
        #expect(away.place == nil)
        #expect(!away.attended)
    }

    @Test("a reminder is due within the lead, once")
    func remindsWithinLead() {
        let now = Date()
        let soon = meeting(start: now.addingTimeInterval(4 * 60))
        let later = meeting("later", start: now.addingTimeInterval(20 * 60))
        let started = meeting("started", start: now.addingTimeInterval(-60))
        #expect(Agenda.due([soon, later, started], at: now, reminded: []) == [soon])
        #expect(Agenda.due([soon], at: now, reminded: [Agenda.reminderKey(soon)]).isEmpty)
    }

    @Test("no reminder for what you will not attend")
    func skipsDeclinedCancelledAllDay() {
        let start = Date().addingTimeInterval(2 * 60)
        let skipped = [
            meeting("declined", start: start, response: .declined),
            meeting("cancelled", start: start, cancelled: true),
            meeting("allday", start: start, allDay: true),
        ]
        #expect(Agenda.due(skipped, at: Date(), reminded: []).isEmpty)
    }

    @Test("a meeting moved later reminds again")
    func movedMeetingRemindsAgain() {
        let now = Date()
        let before = meeting(start: now.addingTimeInterval(3 * 60))
        let moved = meeting(start: now.addingTimeInterval(4 * 60))
        #expect(Agenda.due([moved], at: now, reminded: [Agenda.reminderKey(before)]) == [moved])
    }

    @Test("the edges of the fetched range are trimmed and days are grouped")
    func trimsAndGroups() {
        let week = Agenda.weekStart(of: Date())
        let end = Calendar.current.date(byAdding: .day, value: 7, to: week)!
        let early = meeting("early", start: week.addingTimeInterval(-3 * 3600))
        let leave = meeting("leave", start: week.addingTimeInterval(-86400), minutes: 3 * 1440)
        let monday = meeting("monday", start: week.addingTimeInterval(10 * 3600))
        let next = meeting("next", start: end.addingTimeInterval(3600))
        let kept = Agenda.within([monday, next, early, leave], from: week, to: end)
        #expect(kept.map(\.id) == ["leave", "monday"])
        let days = Agenda.grouped(kept, from: week)
        #expect(days.count == 1)
        #expect(days[0].day == week)
    }

    @Test("a reminder banner names the meeting, or only the time when text is hidden")
    func reminderBanner() throws {
        let start = Date().addingTimeInterval(4 * 60)
        let shown = try #require(Notifier.reminder(for: meeting(start: start), hidingText: false))
        #expect(shown.chat == nil)
        #expect(shown.who == "Sync")
        #expect(shown.body.hasPrefix("Starts at "))
        let hidden = try #require(Notifier.reminder(for: meeting(start: start), hidingText: true))
        #expect(hidden.who == "Meeting")
    }
}
