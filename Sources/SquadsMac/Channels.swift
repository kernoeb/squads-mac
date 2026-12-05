import Foundation

/// A channel of one of your teams, as `teams channels` gives it.
struct Channel: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let teamID: String
    let team: String
    var unread: Bool
    /// Shown in Teams' own sidebar rather than hidden.
    let favorite: Bool
    let lastActivity: Date?

    /// A channel id has this shape, a chat id never does.
    static func isChannel(_ id: String) -> Bool { id.hasSuffix("@thread.tacv2") }
}

extension Channel: Decodable {
    private enum Key: String, CodingKey {
        case id, name, team, unread, favorite
        case teamID = "team_id"
        case lastActivity = "last_activity"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        teamID = try c.decodeIfPresent(String.self, forKey: .teamID) ?? ""
        team = try c.decodeIfPresent(String.self, forKey: .team) ?? ""
        unread = (try c.decodeIfPresent(String.self, forKey: .unread)) == "Yes"
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        lastActivity = (try c.decodeIfPresent(String.self, forKey: .lastActivity))
            .flatMap(Timestamp.parse)
    }
}

/// Every channel of every team you belong to, read only.
@MainActor
final class Channels: ObservableObject {
    @Published private(set) var all: [Channel] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published var open: Channel.ID?

    /// Fetched once the tab is first shown, then on every resync.
    private(set) var loaded = false

    func load() async {
        loading = true
        defer { loading = false }
        do {
            let fetched = try await CLI.json([Channel].self, ["teams", "channels"])
            all = fetched
            // Opening a channel reads it, and the fetch can have left before that.
            if let open { markRead(open) }
            error = nil
            loaded = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    func forget() {
        all = []
        error = nil
        open = nil
        loaded = false
    }

    /// The teams in the order Teams lists them, each with its channels.
    var teams: [(team: String, channels: [Channel])] {
        Self.grouped(all)
    }

    nonisolated static func grouped(_ channels: [Channel]) -> [(team: String, channels: [Channel])] {
        var order: [String] = []
        var byTeam: [String: [Channel]] = [:]
        for channel in channels {
            if byTeam[channel.teamID] == nil { order.append(channel.teamID) }
            byTeam[channel.teamID, default: []].append(channel)
        }
        return order.map { id in
            let channels = byTeam[id] ?? []
            return (channels.first?.team ?? "", channels)
        }
    }

    /// What a folded team lists: its favourites, and the channel on screen
    /// even when it is not one, so the highlight never points at nothing.
    nonisolated static func shown(_ channels: [Channel], all: Bool, open: Channel.ID?) -> [Channel] {
        all ? channels : channels.filter { $0.favorite || $0.id == open }
    }

    /// Clears the badge here and tells Teams in the background.
    func markRead(_ id: Channel.ID) {
        guard let at = all.firstIndex(where: { $0.id == id }), all[at].unread else { return }
        all[at].unread = false
        Task.detached(priority: .utility) { _ = try? await CLI.run(["chats", "read", id]) }
    }

    /// A post landing in a channel you are not looking at.
    func apply(_ event: StreamEvent, me: String?) {
        if case .unread(let id, let unread) = event {
            guard let at = all.firstIndex(where: { $0.id == id }), !unread || id != open else { return }
            all[at].unread = unread
            return
        }
        // A delete arrives as an emptied message, and is not news.
        guard case .message(let post) = event, post.chat != open, post.fromMRI != me,
              !Conversation.deletes(post),
              let at = all.firstIndex(where: { $0.id == post.chat })
        else { return }
        all[at].unread = true
    }
}
