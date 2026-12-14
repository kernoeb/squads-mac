import SwiftUI

/// One week of the Outlook calendar, day by day.
struct CalendarView: View {
    @ObservedObject var agenda: Agenda
    let theme: Theme

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider().overlay(theme.rule)
            content
        }
        // The minute hand moves on: what has ended dims, and today stays today.
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { now = $0 }
    }

    @State private var now = Date()

    private var bar: some View {
        HStack(spacing: 10) {
            Text(Self.range(from: agenda.week))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.text)
            if agenda.loading {
                ProgressView().controlSize(.mini)
            }
            Spacer()
            step("chevron.left", key: .leftArrow, help: "Previous week (←)") { agenda.move(by: -1) }
            Button("Today") { agenda.showToday() }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(onThisWeek ? theme.dim : theme.text)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(theme.panel.opacity(0.7)))
                .disabled(onThisWeek)
            step("chevron.right", key: .rightArrow, help: "Next week (→)") { agenda.move(by: 1) }
        }
        .padding(.horizontal, Row.side + 6)
        .padding(.vertical, 10)
    }

    private var onThisWeek: Bool { agenda.week == Agenda.weekStart(of: now) }

    private func step(
        _ symbol: String, key: KeyEquivalent, help: String, act: @escaping () -> Void
    ) -> some View {
        Button(action: act) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.dim)
        // No text field is on screen with the calendar, so a bare arrow is free.
        .keyboardShortcut(key, modifiers: [])
        .help(help)
    }

    @ViewBuilder
    private var content: some View {
        if let error = agenda.error, agenda.meetings.isEmpty {
            centred(error, color: Color(hex: 0xE05561))
        } else if agenda.meetings.isEmpty, !onThisWeek || agenda.loading {
            centred(agenda.loading ? "" : "Nothing in your calendar this week", color: theme.dim)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(sections, id: \.day) { day in
                        DaySection(day: day.day, meetings: day.meetings, now: now, theme: theme)
                    }
                }
                .frame(maxWidth: Row.column, alignment: .leading)
                .padding(.horizontal, Row.side + 6)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollContentBackground(.hidden)
        }
    }

    /// The days that hold something, and today even when it holds nothing:
    /// a missing heading reads as "not shown", not as "free".
    private var sections: [(day: Date, meetings: [Meeting])] {
        let days = agenda.days
        let today = Agenda.calendar.startOfDay(for: now)
        guard onThisWeek, !days.contains(where: { $0.day == today }) else { return days }
        return (days + [(today, [])]).sorted { $0.day < $1.day }
    }

    private func centred(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
            .frame(maxWidth: 420)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// "7 – 13 December 2026", or across a month "30 November – 6 December 2026".
    static func range(from start: Date) -> String {
        let end = Agenda.calendar.date(byAdding: .day, value: 6, to: start) ?? start
        let sameMonth = Agenda.calendar.isDate(start, equalTo: end, toGranularity: .month)
        let first = Agenda.format(start, sameMonth ? "d" : "d MMMM")
        return "\(first) – \(Agenda.format(end, "d MMMM yyyy"))"
    }
}

private struct DaySection: View {
    let day: Date
    let meetings: [Meeting]
    let now: Date
    let theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(Agenda.format(day, "EEEE d MMMM"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isToday ? theme.accent : theme.dim)
                if isToday {
                    Text("Today")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(theme.accent)
                }
            }
            .padding(.bottom, 2)
            if meetings.isEmpty {
                Text("Nothing today")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.dim)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
            ForEach(meetings) { meeting in
                MeetingRow(meeting: meeting, now: now, theme: theme)
            }
        }
    }

    private var isToday: Bool { Agenda.calendar.isDate(day, inSameDayAs: now) }
}

private struct MeetingRow: View {
    let meeting: Meeting
    let now: Date
    let theme: Theme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(bar)
                .frame(width: 3)
            Text(time)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(theme.dim)
                .frame(width: 92, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.subject.isEmpty ? "No title" : meeting.subject)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.text)
                    .strikethrough(meeting.cancelled)
                    .lineLimit(2)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.dim)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(happening ? theme.accent.opacity(0.12) : .clear)
        }
        .opacity(over || meeting.cancelled || meeting.response == .declined ? 0.5 : 1)
        .textSelection(.enabled)
    }

    private var over: Bool { meeting.end <= now }
    private var happening: Bool { meeting.start <= now && now < meeting.end && !meeting.allDay }

    /// Solid for what you will attend, hollow-looking for what you have not answered.
    private var bar: Color {
        switch meeting.response {
        case .organizer, .accepted: theme.accent
        case .tentativelyAccepted, .notResponded, .none: theme.accent.opacity(0.35)
        case .declined: theme.dim.opacity(0.4)
        }
    }

    private var time: String {
        guard !meeting.allDay else { return "All day" }
        let start = Agenda.format(meeting.start, "HH:mm")
        let end = Agenda.format(meeting.end, "HH:mm")
        return "\(start) – \(end)"
    }

    private var detail: String {
        var parts: [String] = []
        if meeting.cancelled { parts.append("Cancelled") }
        switch meeting.response {
        case .notResponded: parts.append("Not answered")
        case .tentativelyAccepted: parts.append("Tentative")
        case .declined: parts.append("Declined")
        case .organizer, .accepted, .none: break
        }
        if let place = meeting.place { parts.append(place) }
        if meeting.response != .organizer, !meeting.organizer.isEmpty {
            parts.append(meeting.organizer)
        }
        return parts.joined(separator: " · ")
    }
}

/// The calendar's or the mail's entry above the chat list.
struct PaneRow: View {
    let symbol: String
    let title: String
    let selected: Bool
    let theme: Theme
    var badge: String?

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.accent)
                .frame(width: 30, height: 30)
                .background(Circle().fill(theme.accent.opacity(0.16)))
            Text(title)
                .font(.system(size: 13, weight: badge == nil ? .regular : .semibold))
                .foregroundStyle(theme.text)
            Spacer(minLength: 4)
            if let badge {
                Text(badge)
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Capsule().fill(theme.accent))
            }
        }
        .padding(.horizontal, Row.side)
        .padding(.vertical, 7)
        .background(selected ? theme.accent.opacity(0.16) : .clear)
    }
}
