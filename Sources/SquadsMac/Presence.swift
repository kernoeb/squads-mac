import SwiftUI

/// What Teams says someone is doing.
///
/// The service sends more values than a dot can show, so several share a
/// colour: an idle variant is still the state it went idle from, and "be right
/// back" is a kind of away.
enum Availability: Sendable, CaseIterable {
    case available
    case availableIdle
    case busy
    case busyIdle
    case doNotDisturb
    case away
    case beRightBack
    case offline
    /// The service's own answer for someone it knows nothing about, and what
    /// anything unrecognised becomes.
    case unknown

    /// The value as Teams spells it on the wire.
    var wire: String {
        switch self {
        case .available: return "Available"
        case .availableIdle: return "AvailableIdle"
        case .busy: return "Busy"
        case .busyIdle: return "BusyIdle"
        case .doNotDisturb: return "DoNotDisturb"
        case .away: return "Away"
        case .beRightBack: return "BeRightBack"
        case .offline: return "Offline"
        case .unknown: return "PresenceUnknown"
        }
    }

    /// Reads what the stream sent. Teams has added values before and will
    /// again, so anything unknown is grey rather than nothing.
    static func of(_ raw: String) -> Availability {
        all[raw.lowercased()] ?? .unknown
    }

    private static let all: [String: Availability] = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0.wire.lowercased(), $0) }
    )

    /// What to call it. The idle variants are not worth telling anyone about.
    var label: String {
        switch self {
        case .available, .availableIdle: return "Available"
        case .busy, .busyIdle: return "Busy"
        case .doNotDisturb: return "Do not disturb"
        case .away, .beRightBack: return "Away"
        case .offline: return "Offline"
        case .unknown: return "Unknown"
        }
    }

    /// Teams' own four dot colours, so the window matches every other client.
    var colour: Color {
        switch self {
        case .available, .availableIdle: return Color(hex: 0x92C353)
        case .busy, .busyIdle, .doNotDisturb: return Color(hex: 0xC4314B)
        case .away, .beRightBack: return Color(hex: 0xFFC107)
        case .offline, .unknown: return Color(hex: 0x8A8886)
        }
    }
}

/// Who is available, as the push stream reports it.
///
/// No fetch of its own. The CLI subscribes to the people you chat with when the
/// watch starts, and Teams answers with the state of every one of them within
/// the same moment, so the stream is both the snapshot and the updates.
@MainActor
final class Presences {
    static let shared = Presences()

    /// One person's availability, and nothing else.
    ///
    /// Its own object so a colleague going away redraws that dot. A single
    /// store publishes to every row on screen, and the burst that lands when
    /// the socket connects is a hundred events in one tick.
    @MainActor
    final class Slot: ObservableObject {
        /// Nil until Teams says something. Nobody subscribed to has no dot
        /// rather than a grey one: a federated or external contact would
        /// otherwise look permanently offline.
        @Published fileprivate(set) var availability: Availability?

        fileprivate init(_ availability: Availability? = nil) {
            self.availability = availability
        }
    }

    private var slots: [String: Slot] = [:]

    /// Stands in for a chat with nobody to show a dot for. It never changes.
    private let nobody = Slot()

    /// This person's slot, made on first ask, by either the view drawing them
    /// or the event naming them — the order of those two is not fixed.
    func slot(of id: String?) -> Slot {
        guard let id, !id.isEmpty else { return nobody }
        if let slot = slots[id] { return slot }
        let slot = Slot()
        slots[id] = slot
        return slot
    }

    func apply(_ event: StreamEvent) {
        guard case .presence(let user, let availability) = event else { return }
        // An empty availability is a line missing its field, not a state Teams
        // reported. Taking it would grey out a dot over what it last said.
        guard !user.isEmpty, !availability.isEmpty else { return }

        let state = Availability.of(availability)
        let slot = slot(of: user)
        // The burst that lands on every connect repeats everyone's state.
        // Writing back an unchanged one still redraws the row, and a redraw
        // asks the window for its size, which lays the whole list out.
        guard slot.availability != state else { return }
        slot.availability = state
    }

    /// Drops everyone. A new sign-in can be a different account, and the watch
    /// it starts subscribes to a different set of people.
    func forget() {
        // Blanked as well as dropped: a dot still on screen holds its own slot
        // and would otherwise keep showing the old account's answer.
        for slot in slots.values { slot.availability = nil }
        slots = [:]
    }
}
