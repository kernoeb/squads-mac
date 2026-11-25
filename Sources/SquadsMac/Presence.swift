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
/// The stream is both the snapshot and the updates, but its socket can take
/// several seconds to connect. One fetch at launch paints the dots before it.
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

    /// One row of `users presence --users`.
    struct Row: Decodable, Sendable {
        let id: String
        let availability: String
    }

    /// Reads everyone's state once, for the dots to show before the stream
    /// connects. A slot the stream has already filled is newer, so it is kept.
    func fetch(_ ids: [String]) async {
        let ids = Array(Set(ids.filter { !$0.isEmpty })).sorted()
        guard !ids.isEmpty,
            let rows = try? await CLI.json(
                [Row].self, ["users", "presence", "--users", ids.joined(separator: ","), "--format", "json"]
            )
        else { return }
        fill(rows)
    }

    /// Takes what the fetch read, for every slot the stream has not filled.
    func fill(_ rows: [Row]) {
        for row in rows {
            let slot = slot(of: row.id)
            guard slot.availability == nil else { continue }
            let state = Availability.of(Self.wire(row.availability))
            guard state != .unknown else { continue }
            slot.availability = state
        }
    }

    /// The command prints a label for people, "🔴 Do Not Disturb", where the
    /// stream sends "DoNotDisturb". Its letters are the same word.
    nonisolated static func wire(_ label: String) -> String {
        String(label.unicodeScalars.filter { CharacterSet.letters.contains($0) && $0.isASCII }.map(Character.init))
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
