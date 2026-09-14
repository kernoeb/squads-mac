import Foundation

/// The chat list as the last run left it, so a launch paints real rows rather
/// than a skeleton.
///
/// What a snapshot is still right about hours later: which chats you have, what
/// they are called, and who is in them. Unread is not on that list. It is a
/// claim about this minute, so there is no field for one here, and a restored
/// row is drawn read until the fetch says otherwise.
enum ChatsCache {
    /// One chat, minus everything that goes stale.
    struct Row: Codable, Equatable, Sendable {
        let id: String
        let title: String
        let members: Int
        let kind: String
        let people: [Chat.Person]
    }

    /// The rows to paint, or nil when there is no file, it is too old, or it
    /// was written by a build that meant something else by it.
    static func read(from file: URL = Self.file, now: Date = Date()) -> [Row]? {
        guard
            let data = try? Data(contentsOf: file),
            let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
            snapshot.version == version,
            now.timeIntervalSince(snapshot.written) < keepFor,
            !snapshot.chats.isEmpty
        else { return nil }
        return snapshot.chats
    }

    static func write(_ rows: [Row], to file: URL = Self.file, at written: Date = Date()) {
        guard let data = try? JSONEncoder().encode(Snapshot(written: written, chats: rows)) else {
            return
        }
        try? data.write(to: file, options: .atomic)
    }

    /// Keeps the list for the next launch. Not waited on, and off the main
    /// actor: nothing on screen depends on it.
    static func keep(_ chats: [Chat]) {
        let rows = chats.map(Row.init)
        Task.detached(priority: .background) { write(rows) }
    }

    /// Throws the snapshot away, for a sign-out: the next launch must not
    /// paint chats the account on it can no longer see.
    static func forget(file: URL = Self.file) {
        try? FileManager.default.removeItem(at: file)
    }

    /// Beside the avatars and kept for the same week. Both answer questions
    /// about people that change slowly and cost a round trip to ask again.
    static let file = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)
        .first?
        .appending(path: "squads-mac-chats.json")
        ?? FileManager.default.temporaryDirectory.appending(path: "squads-mac-chats.json")

    static let keepFor: TimeInterval = 7 * 24 * 60 * 60

    /// Bumped when `Row` changes shape, so an older file is ignored rather than
    /// decoded into something that no longer means the same thing.
    static let version = 1

    private struct Snapshot: Codable {
        var version = ChatsCache.version
        var written: Date
        var chats: [Row]
    }
}

extension ChatsCache.Row {
    init(_ chat: Chat) {
        id = chat.id
        title = chat.title
        members = chat.members
        kind = chat.kind
        people = chat.people
    }
}
