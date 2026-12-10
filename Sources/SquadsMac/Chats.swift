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
    /// A one-to-one chat. Read off the id, which Teams gives that shape only:
    /// the member count also holds any Teams app added to it.
    var isDirect: Bool { id.hasSuffix("@unq.gbl.spaces") || members <= 2 }
    var isNotes: Bool { kind == Chats.notesKind }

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

    init() {}

    /// A list that already has rows. The app fills one from the cache and the
    /// fetch; this is for tests that need a badge to act on.
    init(showing rows: [Chat]) {
        all = rows
    }

    /// Your own Notes chat, which `chats list` never returns.
    ///
    /// Teams keeps it apart from the others and the CLI addresses it by a fixed
    /// id of its own. Every ordinary command takes that id — `chats messages`,
    /// `send`, `reply`, `delete` all answer for it — so once the row is in the
    /// list it behaves like any other chat.
    nonisolated static let notesKind = "notes"
    nonisolated static let notes = Chat(
        id: "48:notes", title: "Notes", members: 1, kind: notesKind, unread: false
    )

    /// The list with Notes at the top of it. Idempotent, because the row is
    /// written to the cache along with the rest and comes back from it.
    nonisolated static func withNotes(_ chats: [Chat]) -> [Chat] {
        [notes] + chats.filter { $0.id != notes.id }
    }

    func load() async {
        loading = true
        defer { loading = false }
        // Noted before the request goes out, so a badge marked while it was in
        // flight can be told from one the fetch already knew about.
        let asked = Date()
        do {
            // `--with-members` is what carries the member IDs the avatars need.
            // It costs no extra request: the CLI already has them.
            let fetched = try await CLI.json([Chat].self, ["chats", "list", "--with-members"])
            let unreceipted = open.map { receipts[$0] == .failed } ?? false
            let fresh = Set(marked.filter { $0.value > asked }.keys)
            all = Self.withNotes(
                Self.reconciled(fetched, keeping: fresh, open: open, unreceipted: unreceipted)
            )
            marked = marked.filter { fresh.contains($0.key) }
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
        marked = [:]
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
        all = Self.withNotes(Self.restored(rows))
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
    /// `keeping` is the badges marked here while the fetch was in flight: a
    /// message that arrived after the request went out cannot be in what came
    /// back. Every other badge defers to the service, which is what lets a chat
    /// read on your phone stop being unread here.
    ///
    /// The chat on screen goes the other way — the service lags the read
    /// receipt just sent, so its word alone does not put the badge back while
    /// you are reading. `unreceipted` is the exception: telling Teams failed,
    /// so the chat really is unread and saying otherwise would hide a broken
    /// write.
    ///
    /// Rows restored from disk carry no unread, so nothing here can resurrect a
    /// badge from a snapshot; only this session's own knowledge survives.
    nonisolated static func reconciled(
        _ fetched: [Chat], keeping fresh: Set<Chat.ID>, open: Chat.ID?, unreceipted: Bool
    ) -> [Chat] {
        fetched.map { chat in
            var chat = chat
            if fresh.contains(chat.id), chat.id != open { chat.unread = true }
            if chat.id == open { chat.unread = unreceipted && chat.unread }
            return chat
        }
    }

    func apply(_ event: StreamEvent) {
        // Your own read marker moved, here or on another device. This is the
        // only event that speaks for you: a `read` on the stream is a colleague
        // moving theirs, which says nothing about what you have seen.
        if case .unread(let chat, let unread) = event {
            unread ? raise(chat) : clear(chat)
            return
        }
        guard case .message(let post) = event else { return }
        // The fetch returns the 50 most recent chats, so one quiet since then
        // is not here. Teams now ranks it first, so fetching again brings it in.
        guard let at = all.firstIndex(where: { $0.id == post.chat }) else {
            fetchAgain()
            return
        }

        var chat = all.remove(at: at)
        if chat.id != open, post.fromMRI != me {
            chat.unread = true
            marked[chat.id] = Date()
        }
        all.insert(chat, at: 0)
        // Read as it lands: a message arriving in the chat you are looking at
        // is one you have seen, so Teams is told rather than left to call it
        // unread on the next refresh.
        if chat.id == open, post.fromMRI != me { markRead(chat.id) }
    }

    /// What a message for a chat missing from the list runs. Swappable so a
    /// test can count it without starting a CLI.
    lazy var refetch: () async -> Void = { [weak self] in await self?.load() }
    private var refetching = false

    /// One fetch for a burst: the first is enough, since the messages that
    /// started it are already on the service when it goes out.
    private func fetchAgain() {
        guard !refetching else { return }
        refetching = true
        Task { [weak self] in
            guard let self else { return }
            await refetch()
            refetching = false
        }
    }

    /// Puts a chat you have just written in at the top. The stream echoes your
    /// own message too, but only if the socket is up when it is sent.
    func lift(_ id: Chat.ID) {
        guard let at = all.firstIndex(where: { $0.id == id }), at > 0 else { return }
        all.insert(all.remove(at: at), at: 0)
    }

    /// Call when a chat is put on screen, and when one arrives in the chat
    /// already there. Clears the badge here and tells Teams in the background.
    func markRead(_ id: Chat.ID) {
        clear(id)
        tell(id)
    }

    /// Takes the badge off, and forgets that this session put it there.
    private func clear(_ id: Chat.ID) {
        marked[id] = nil
        guard let at = all.firstIndex(where: { $0.id == id }), all[at].unread else { return }
        all[at].unread = false
    }

    /// Puts the badge on. Never for the chat on screen: you are reading it, and
    /// the receipt for it may still be going out.
    private func raise(_ id: Chat.ID) {
        guard id != open else { return }
        guard let at = all.firstIndex(where: { $0.id == id }), !all[at].unread else { return }
        all[at].unread = true
        marked[id] = Date()
    }

    /// When this session marked each chat unread, so a fetch can tell a badge
    /// it raced from one it is entitled to clear.
    private var marked: [Chat.ID: Date] = [:]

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
        marked[id] = Date()
    }
}
