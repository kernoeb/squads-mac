import Foundation

/// One row of `squads-cli chats list`.
struct Chat: Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var members: Int
    var kind: String
    var unread: Bool
    /// Everyone in the chat but you, in the order Teams lists them. Empty for a
    /// chat with only yourself in it, and for anyone the CLI could not name.
    var people: [Person] = []

    var isMeeting: Bool { kind == "meeting" }

    /// One other member. Enough to draw a face: the ID fetches the photo, the
    /// name is what the initials fall back to.
    struct Person: Codable, Equatable, Sendable {
        let id: String
        let name: String
    }

    /// The CLI writes unread as "Yes"/"No" for its table output.
    private enum Key: String, CodingKey {
        case id, title, members, unread, people
        case kind = "chat_type"
    }
}

extension Chat: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        members = try c.decodeIfPresent(Int.self, forKey: .members) ?? 0
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "chat"
        unread = (try c.decodeIfPresent(String.self, forKey: .unread)) == "Yes"
        people = try c.decodeIfPresent([Person].self, forKey: .people) ?? []
    }
}

/// The chat list, and which of them have something you have not read.
@MainActor
final class Chats: ObservableObject {
    @Published private(set) var all: [Chat] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    /// The chat on screen. Nothing it receives counts as unread.
    @Published var open: Chat.ID?

    /// Your own MRI, so your own messages never light up the list.
    var me: String?

    func load() async {
        loading = true
        defer { loading = false }
        do {
            // `--with-members` is what carries the member IDs the avatars need.
            // It costs no extra request: the CLI already has them.
            let fetched = try await CLI.json([Chat].self, ["chats", "list", "--with-members"])
            let unreceipted = open.map { receipts[$0] == .failed } ?? false
            all = Self.reconciled(fetched, with: all, open: open, unreceipted: unreceipted)
            error = nil
            ChatsCache.keep(all)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Drops everything the old token fetched, the snapshot on disk included.
    /// A new sign-in can be a different account, and the cache carries no note
    /// of whose chats it holds.
    func forget() {
        all = []
        error = nil
        open = nil
        receipts = [:]
        ChatsCache.forget()
    }

    /// Paints the list the last run left behind, so the window opens on real
    /// rows. Nothing to do on a genuinely first run, where the skeleton is
    /// still the honest answer, nor once a fetch has landed and replaced it.
    func restore() async {
        guard all.isEmpty else { return }
        guard let rows = await Self.cached() else { return }
        // Again: the fetch can land while the file is being read.
        guard all.isEmpty else { return }
        all = Self.restored(rows)
    }

    /// Off the main actor: this reads a file and decodes it.
    private nonisolated static func cached() async -> [ChatsCache.Row]? { ChatsCache.read() }

    /// What a restored list is allowed to claim: everything the file holds, and
    /// read.
    ///
    /// The cache is the third thing with an opinion about unread, and the only
    /// one that cannot be right: a chat read on your phone an hour ago would
    /// light up here for nothing, and a message that arrived since would not.
    /// So it never carries one, and `reconciled` then sees no badge to keep and
    /// takes the fetch at its word — which is what brings the real badges in.
    nonisolated static func restored(_ rows: [ChatsCache.Row]) -> [Chat] {
        rows.map {
            Chat(
                id: $0.id, title: $0.title, members: $0.members, kind: $0.kind,
                unread: false, people: $0.people
            )
        }
    }

    /// What the list shows once a fetch lands, given what is already on screen.
    ///
    /// Unread marked here since the last fetch is not in what came back: the
    /// service only counts what its own clients have seen. The chat on screen
    /// goes the other way — the service lags the read receipt just sent, so its
    /// word alone does not put the badge back while you are reading.
    ///
    /// `unreceipted` is the exception: telling Teams failed, so the chat really
    /// is unread and saying otherwise would hide a broken write.
    ///
    /// Rows restored from disk carry no unread, so nothing here can resurrect a
    /// badge from a snapshot; only this session's own knowledge survives.
    nonisolated static func reconciled(
        _ fetched: [Chat], with shown: [Chat], open: Chat.ID?, unreceipted: Bool
    ) -> [Chat] {
        let stillUnread = Set(shown.filter(\.unread).map(\.id))
        return fetched.map { chat in
            var chat = chat
            if stillUnread.contains(chat.id), chat.id != open { chat.unread = true }
            if chat.id == open { chat.unread = unreceipted && chat.unread }
            return chat
        }
    }

    func apply(_ event: StreamEvent) {
        // A read marker moved, but Teams does not say whose. Clearing the badge
        // on it would wipe a group chat the moment anyone else looked at it.
        guard case .message(let post) = event else { return }
        guard let at = all.firstIndex(where: { $0.id == post.chat }) else { return }

        var chat = all.remove(at: at)
        if chat.id != open, post.fromMRI != me { chat.unread = true }
        all.insert(chat, at: 0)
        // Read as it lands: a message arriving in the chat you are looking at
        // is one you have seen, so Teams is told rather than left to call it
        // unread on the next refresh.
        if chat.id == open, post.fromMRI != me { markRead(chat.id) }
    }

    /// Call when a chat is put on screen, and when one arrives in the chat
    /// already there. Clears the badge here and tells Teams in the background.
    func markRead(_ id: Chat.ID) {
        if let at = all.firstIndex(where: { $0.id == id }), all[at].unread {
            all[at].unread = false
        }
        tell(id)
    }

    /// Whether Teams has been told, per chat. Only a failure is acted on: it is
    /// what stops `reconciled` hiding a chat that really is still unread.
    private enum Receipt { case sent, failed }
    private var receipts: [Chat.ID: Receipt] = [:]

    /// Chats whose receipt is in flight, and those owed another because a
    /// message landed while one was going out.
    private var marking: Set<Chat.ID> = []
    private var owed: Set<Chat.ID> = []

    /// Moves the chat's read watermark in Teams. Nothing waits on it: the badge
    /// is already gone, and opening a chat must not hang on a housekeeping call.
    private func tell(_ id: Chat.ID) {
        // One at a time per chat. A burst of messages would otherwise start a
        // process each, all writing the same watermark.
        guard !marking.contains(id) else {
            owed.insert(id)
            return
        }
        marking.insert(id)
        Task { [weak self] in
            let failure = await Self.receipt(for: id)
            guard let self else { return }
            marking.remove(id)
            receipts[id] = failure == nil ? .sent : .failed
            // Not a dialog: a background write is not worth interrupting
            // anyone over. The badge coming back is what says it did not work.
            if let failure {
                restore(id)
                FileHandle.standardError.write(Data("could not mark \(id) read: \(failure)\n".utf8))
            }
            if owed.remove(id) != nil { tell(id) }
        }
    }

    /// Off the main actor: this runs a process and a network round trip.
    private nonisolated static func receipt(for id: Chat.ID) async -> String? {
        do {
            _ = try await CLI.run(["chats", "read", id])
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// The write failed, so as far as Teams knows the chat is unread. The badge
    /// goes back rather than the window claiming something it did not manage.
    private func restore(_ id: Chat.ID) {
        guard let at = all.firstIndex(where: { $0.id == id }) else { return }
        all[at].unread = true
    }
}
