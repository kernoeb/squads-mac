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
            ChannelsCache.keep(fetched)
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
        ChannelsCache.forget()
    }

    /// Paints the list the last run left, until the fetch lands. Unread is
    /// not kept: it is a claim about this minute.
    func restore() async {
        guard all.isEmpty, let rows = await Task.detached(operation: { ChannelsCache.read() }).value
        else { return }
        guard all.isEmpty else { return }
        all = rows.map(\.channel)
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

/// The channel list as the last run left it. `teams channels` takes about
/// 3 seconds, so the tab paints this first.
enum ChannelsCache {
    struct Row: Codable, Equatable, Sendable {
        let id: String
        let name: String
        let teamID: String
        let team: String
        let favorite: Bool

        var channel: Channel {
            Channel(
                id: id, name: name, teamID: teamID, team: team,
                unread: false, favorite: favorite, lastActivity: nil
            )
        }
    }

    static func read(from file: URL = Self.file, now: Date = Date()) -> [Row]? {
        guard
            let data = try? Data(contentsOf: file),
            let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
            snapshot.version == version,
            now.timeIntervalSince(snapshot.written) < ChatsCache.keepFor,
            !snapshot.channels.isEmpty
        else { return nil }
        return snapshot.channels
    }

    static func write(_ rows: [Row], to file: URL = Self.file, at written: Date = Date()) {
        guard let data = try? JSONEncoder().encode(Snapshot(written: written, channels: rows)) else {
            return
        }
        try? data.write(to: file, options: .atomic)
    }

    static func keep(_ channels: [Channel]) {
        let rows = channels.map {
            Row(id: $0.id, name: $0.name, teamID: $0.teamID, team: $0.team, favorite: $0.favorite)
        }
        Task.detached(priority: .background) { write(rows) }
    }

    static func forget(file: URL = Self.file) {
        try? FileManager.default.removeItem(at: file)
    }

    static let file = ChatsCache.file.deletingLastPathComponent()
        .appending(path: "squads-mac-channels.json")

    static let version = 1

    private struct Snapshot: Codable {
        var version = ChannelsCache.version
        var written: Date
        var channels: [Row]
    }
}
