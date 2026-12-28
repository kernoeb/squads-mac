import AppKit
import Combine
import Foundation

/// One message on screen.
struct Message: Identifiable, Equatable {
    let id: String
    var author: String
    var authorMRI: String
    var at: Date
    var blocks: [HTMLBlock]
    var mine: Bool
    /// Documents shared with the message. They live beside the text, not in it.
    var files: [Attachment] = []
    /// Rewritten since it was sent, here or on another device.
    var edited = false
    /// The HTML the box opens when you edit it. Nil when it cannot be edited:
    /// someone else's, no words, or a clip the CLI refuses to lose.
    var editable: String?
    /// Who reacted and with what, in the order Teams groups them.
    var reactions: [Reaction] = []
    /// In a channel, the post this message belongs to: its own id for the post
    /// itself. Nil in a chat, where nothing is threaded.
    var thread: ID?

    var isReply: Bool { thread != nil && thread != id }

    static func == (lhs: Message, rhs: Message) -> Bool {
        lhs.id == rhs.id
            && lhs.author == rhs.author
            && lhs.authorMRI == rhs.authorMRI
            && lhs.mine == rhs.mine
            && lhs.at == rhs.at
            && lhs.edited == rhs.edited
            && lhs.editable == rhs.editable
            && lhs.files == rhs.files
            && lhs.reactions == rhs.reactions
            && lhs.blocks == rhs.blocks
            && lhs.thread == rhs.thread
    }
}

extension Message {
    /// The order a conversation is read in.
    ///
    /// Time first, then the id, because Teams numbers a message with the
    /// millisecond it was written: it separates two messages whose recorded
    /// times are equal, and it agrees with the clock when they are not.
    static func before(_ one: Message, _ other: Message) -> Bool {
        one.at == other.at ? rank(one.id) < rank(other.id) : one.at < other.at
    }

    /// Every source of messages put in the one order. Fetch, push, cache and
    /// outbox all arrive in an order of their own, and none of them is it.
    static func ordered(_ messages: [Message]) -> [Message] {
        messages.sorted(by: before)
    }

    /// A channel's order: each post followed by its replies, and the post most
    /// recently replied to last, so whatever is new is at the end.
    static func threaded(_ messages: [Message]) -> [Message] {
        let threads = Dictionary(grouping: ordered(messages)) { $0.thread ?? $0.id }
        return threads.values
            .sorted { before($0.last!, $1.last!) }
            .flatMap { thread in
                // The post first, even when a reply was stamped earlier.
                thread.filter { !$0.isReply } + thread.filter(\.isReply)
            }
    }

    /// A message id as the number Teams means by it, so 100 follows 99 rather
    /// than preceding it. Anything unparseable sorts before every real id.
    private static func rank(_ id: ID) -> (Int64, String) {
        (Int64(id) ?? .min, id)
    }

    /// A new author, a new day, or a long pause starts a new group.
    static let groupGap: TimeInterval = 5 * 60

    /// Whether a message shows its author, or continues the one above it.
    ///
    /// The grouping rule Discord and Teams both use: consecutive lines from one
    /// person, close together, read as a single turn.
    static func heads(_ message: Message, after previous: Message?) -> Bool {
        guard let previous else { return true }
        // A new post in a channel starts afresh, whoever wrote the last reply.
        guard previous.thread == message.thread else { return true }
        guard previous.authorMRI == message.authorMRI else { return true }
        guard Calendar.current.isDate(previous.at, inSameDayAs: message.at) else { return true }
        return message.at.timeIntervalSince(previous.at) > groupGap
    }

    /// A message and whether it starts a run, decided together.
    struct Line: Identifiable {
        let message: Message
        let heads: Bool
        /// A reply drawn under its post. One whose post was not fetched is
        /// drawn like a post: there is nothing above it to hang from.
        var indents = false
        var id: Message.ID { message.id }
    }

    /// Runs of lines that share a thread, for a channel drawn as one card per post.
    static func threads(_ lines: [Line]) -> [[Line]] {
        var out: [[Line]] = []
        for line in lines {
            let key = line.message.thread ?? line.id
            if let last = out.last?.last, (last.message.thread ?? last.id) == key {
                out[out.count - 1].append(line)
            } else {
                out.append([line])
            }
        }
        return out
    }

    /// Every message paired with whether it heads a run, in one pass.
    ///
    /// Worked out before the list is built, never looked up while building it.
    /// A lazy list makes a row when the reader scrolls to it, which can be long
    /// after the array that row's place came from, and reaching back into the
    /// live one by that place reads past its end the moment a message has been
    /// deleted.
    static func lines(_ messages: [Message]) -> [Line] {
        let posts = Set(messages.filter { $0.thread == $0.id }.map(\.id))
        return messages.enumerated().map { index, message in
            Line(
                message: message,
                heads: heads(message, after: index > 0 ? messages[index - 1] : nil),
                indents: message.isReply && posts.contains(message.thread ?? "")
            )
        }
    }
}

/// A document shared in a message.
struct Attachment: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    var name: String
    /// The extension Teams recorded, shown when there is one. Nothing carries a
    /// size: `properties.files` has no such field.
    var kind: String
    /// What `chats download-file` is handed. A URL when Teams sent one, which
    /// spares the CLI a scan of the whole conversation.
    var source: String

    /// The name too: the file is saved and opened under it, and the sender
    /// chooses both fields. "run.command" typed as eml would open in Terminal.
    var isEmail: Bool {
        kind.lowercased() == "eml" && (name as NSString).pathExtension.lowercased() == "eml"
    }

    /// Drawn in the message rather than as a chip, the way Teams previews it.
    var isImage: Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff"].contains(kind.lowercased())
    }
}

/// A message you have just typed, on screen before Teams has confirmed it.
struct Pending: Identifiable, Equatable {
    let id = UUID()
    /// The chat it was typed in. It outlives being on screen, so a send that
    /// fails while you are reading somewhere else is still there to retry.
    var chat: Chat.ID = ""
    var text: String
    /// The same with its formatting. Empty for plain words.
    var html = ""
    var at: Date
    /// Why it did not go out. Nil while it is on its way.
    var failure: String?
    /// The message this answers, if any. Kept on the entry rather than on the
    /// model so a retry sends the same reply, not a loose message.
    var replyTo: Message.ID?
    var pictures: [OutgoingPicture] = []
    /// Any other file, with its place on this Mac as the source.
    var files: [Attachment] = []
    /// Messages that cannot be this one: there before it was sent, or already
    /// known to be another. Two images in a row have no words to tell them by.
    var others: Set<Message.ID> = []

    var blocks: [HTMLBlock] { html.isEmpty ? HTMLText.plain(text) : HTMLText.render(html) }
}

/// The message the next send will answer.
struct ReplyTarget: Identifiable, Equatable {
    let id: Message.ID
    let author: String
    /// The first line or so of what they wrote, for the bar above the box.
    let preview: String
}

/// The message of yours the box is rewriting.
struct EditTarget: Identifiable, Equatable {
    let id: Message.ID
    let preview: String
    /// What the box starts with.
    var text: RichText
    /// The images the message was sent with, to tell which ones were taken out.
    var pictures: [String] = []
}

/// An edit Teams did not take, with the words that were typed.
struct FailedEdit: Equatable {
    let chat: Chat.ID
    let target: EditTarget
    let reason: String
}

/// One row of `squads-cli chats messages`. Teams puts HTML in `content`.
struct FetchedMessage: Decodable {
    let id: String
    let content: String?
    let from: String?
    let imDisplayName: String?
    let composeTime: String?
    let originalArrivalTime: String?
    let properties: Properties?
    /// `RichText/Html` or `Text` for something a person typed.
    var messageType: String? = nil
    /// Ends with `;messageid=<post>` in a channel, which is how a reply names
    /// the post it answers.
    var conversationLink: String? = nil

    var thread: String? {
        conversationLink?.components(separatedBy: ";messageid=").dropFirst().first
    }

    struct Properties: Decodable {
        let files: [File]?
        let emotions: [Emotion]?
        /// When the message was deleted, in epoch milliseconds. Teams does not
        /// take a deleted message out of the thread: it leaves it there with no
        /// content and stamps this. Absent or zero on one that is still there.
        let deletetime: Int64?
        /// When it was last edited, the same way.
        let edittime: Int64?

        private enum Key: String, CodingKey { case files, emotions, deletetime, edittime }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            files = try c.decodeIfPresent([File].self, forKey: .files)
            emotions = try c.decodeIfPresent([Emotion].self, forKey: .emotions)
            deletetime = Self.stamp(.deletetime, in: c)
            edittime = Self.stamp(.edittime, in: c)
        }

        /// A number here, but not worth failing a whole fetch over: a thread
        /// that will not decode is a chat that will not open.
        private static func stamp(_ key: Key, in c: KeyedDecodingContainer<Key>) -> Int64? {
            let number = (try? c.decodeIfPresent(Int64.self, forKey: key)) ?? nil
            let text = (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil
            return number ?? text.flatMap { Int64($0) }
        }
    }

    /// One reaction as Teams stores it: a key and everyone who used it.
    struct Emotion: Decodable {
        let key: String
        let users: [User]?

        struct User: Decodable {
            let mri: String
        }
    }

    /// One shared document. Teams stores these as an escaped JSON string; the
    /// CLI has already parsed it by the time the app sees it.
    struct File: Decodable {
        let id: String?
        let itemid: String?
        let fileName: String?
        let fileType: String?
        let objectUrl: String?
        let fileInfo: Info?

        struct Info: Decodable {
            let fileUrl: String?
            let shareUrl: String?
        }
    }
}

extension Attachment {
    /// Nil when the row names no file the window could ever fetch.
    init?(_ raw: FetchedMessage.File) {
        guard let id = raw.id ?? raw.itemid ?? raw.fileName else { return nil }
        // The share link first: the plain path answers 403 until you have
        // opened the link once.
        let urls = [raw.fileInfo?.shareUrl, raw.fileInfo?.fileUrl, raw.objectUrl]
        guard let source = urls.compactMap({ $0 }).first(where: { !$0.isEmpty }) ?? raw.id ?? raw.itemid
        else { return nil }
        self.id = id
        name = raw.fileName ?? "Attachment"
        kind = raw.fileType ?? ""
        self.source = source
    }
}

/// The messages of the chat on screen.
@MainActor
final class Conversation: ObservableObject {
    @Published private(set) var messages: [Message] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    /// Who is typing right now, cleared on a timer because Teams sends no
    /// "stopped typing".
    @Published private(set) var typing: String?

    /// Your own messages, waiting for the real one to come back. Every chat's,
    /// so none is thrown away by opening another one.
    @Published private(set) var outbox: [Pending] = []

    /// The ones belonging to the chat on screen.
    var pending: [Pending] { outbox.filter { $0.chat == chat } }

    /// The .eml files shared here, read far enough to draw as an email.
    @Published private(set) var emails: [Attachment.ID: Email] = [:]
    private var peeking: Set<Attachment.ID> = []

    /// Attachments being fetched, and the ones that could not be.
    @Published private(set) var downloads: [Attachment.ID: Download] = [:]

    enum Download: Equatable {
        case working
        case failed(String)
    }

    @Published private(set) var chat: Chat.ID?

    /// Unsent text per chat. Kept here rather than in the composer, which goes
    /// away while the calendar is on screen.
    var drafts: [Chat.ID: RichText] = [:]

    /// The files waiting to go with that text. Images are in the text itself.
    @Published private(set) var attached: [Chat.ID: [Attachment]] = [:]

    /// Files dropped on the conversation, for the box to put at its caret.
    let dropped = PassthroughSubject<[URL], Never>()

    /// The newest message of yours the other person has read, as a message id.
    /// Zero when nobody has read anything, when the chat is not a direct one,
    /// or when Teams would not say.
    @Published private(set) var readUpTo: Int64 = 0

    /// What the next message answers, and what the composer draws above
    /// itself. Nil for an ordinary message.
    @Published private(set) var replying: ReplyTarget?

    /// The message the box is rewriting. Never set along with `replying`.
    @Published private(set) var editing: EditTarget?

    /// The last edit that failed, kept so its words can be tried again.
    @Published private(set) var failedEdit: FailedEdit?

    /// Whether the chat on screen has exactly one other person in it. A group
    /// has a marker per member, and one of them being ahead is not "read".
    var direct = false
    /// Whether a post landed in the open channel while it was being read.
    private var rereadOwed = false

    private func reread() async {
        repeat {
            rereadOwed = false
            await reload()
        } while rereadOwed && threaded
    }

    /// A team channel: replies drawn under their post, and nothing to send.
    private(set) var threaded = false

    /// Everyone in the chat on screen but you, to name whoever is typing.
    var people: [Chat.Person] = []

    var me: String?
    /// Told which chat a message was just written in, so the list can move it.
    var onSend: ((Chat.ID) -> Void)?
    /// Shown as the author of a message that has not come back yet.
    var myName = ""

    private var typingUntil: Date?
    private var generation = 0

    /// Every chat read this session, so reopening one paints before the network
    /// answers. Bounded: a long session otherwise keeps every chat it touched.
    var cache: [Chat.ID: [Message]] = [:]
    /// Which of them was read least recently, so the oldest is the one dropped.
    private var recent: [Chat.ID] = []
    private var prefetching: Task<Void, Never>?

    /// How many messages to fetch. Enough to scroll back through a morning
    /// without making the first paint slow.
    private nonisolated static let depth = 60

    /// How many chats to keep. Sixty messages each, so this is the memory the
    /// cache is allowed to cost.
    private static let remembered = 12

    func open(_ chat: Chat.ID) async {
        guard chat != self.chat else { return }
        let began = ContinuousClock.now
        self.chat = chat
        rereadOwed = false
        // Set with the id, so no event lands between them on the wrong path.
        threaded = Channel.isChannel(chat)
        typing = nil
        readUpTo = 0
        replying = nil
        editing = nil
        // Painted at once from what was read before. The fetch below corrects it.
        show(cache[chat] ?? [])
        Timing.note(
            messages.isEmpty ? "open, empty" : "open, cached \(messages.count)",
            took: began.duration(to: .now)
        )
        await Timing.step("open, refreshed") { await self.reload() }
    }

    func reload() async {
        guard let chat else { return }
        generation += 1
        let token = generation
        loading = true
        // Only the newest reload owns the flag. A superseded one clearing it
        // would take the skeleton away while its replacement is still
        // fetching, leaving an empty window for the rest of the round trip.
        defer { if token == generation { loading = false } }

        let mine = me
        // Alongside the messages rather than after them: it is a second
        // process, and nothing on screen waits for it.
        async let receipts = Self.receipts(chat, me: mine, direct: direct)
        do {
            let read = try await Self.read(chat, me: mine)
            guard token == generation else { return }
            Emotes.shared.remember(read.flatMap { $0.reactions.map(\.key) })
            show(Self.merged(read, with: messages))
            keep(messages, for: chat)
            settle()
            if error != nil { error = nil }
        } catch {
            guard token == generation else { return }
            self.error = error.localizedDescription
        }
        let upto = await receipts
        // Never backwards: a live event can land while this was in flight, and
        // it is the newer of the two.
        if token == generation, upto > readUpTo { readUpTo = upto }
    }

    /// How far the other person has read. Off the main actor: a process.
    ///
    /// Zero for anything that goes wrong, so a failure shows no eye rather than
    /// claiming a message was read.
    private nonisolated static func receipts(
        _ chat: Chat.ID, me: String?, direct: Bool
    ) async -> Int64 {
        guard direct, let me, !me.isEmpty else { return 0 }
        guard let rows = try? await CLI.json([Receipt].self, ["chats", "receipts", chat]) else {
            return 0
        }
        return horizon(rows, me: me)
    }

    /// One member's read marker, as `chats receipts` prints it.
    struct Receipt: Decodable, Sendable {
        let mri: String
        let read_upto: String
    }

    /// How far everyone but you has read. The furthest, so a chat you have
    /// muted and a bot that never reads cannot hold the marker back.
    nonisolated static func horizon(_ rows: [Receipt], me: String) -> Int64 {
        rows.filter { $0.mri != me }.compactMap { Int64($0.read_upto) }.max() ?? 0
    }

    /// The newest message of yours that is behind the other person's marker.
    ///
    /// Only that one carries the eye. Teams marks how far someone got, not
    /// every message behind it, and a column of eyes would say no more.
    nonisolated static func receipted(in messages: [Message], readUpTo: Int64) -> Message.ID? {
        guard readUpTo > 0 else { return nil }
        // A message id is the compose time in milliseconds, and so is the
        // marker. An id that is not a number cannot be placed, so it is not
        // claimed as read.
        return messages.last { $0.mine && (Int64($0.id) ?? .max) <= readUpTo }?.id
    }

    /// What to show once a fetch lands, given what is already on screen.
    ///
    /// A message pushed while the fetch was in flight is not in what came back,
    /// and neither is one Teams has not finished indexing. Both are kept, and
    /// the id check is what stops them landing twice.
    ///
    /// Only back to the oldest message fetched: what is on screen from before
    /// that belongs to a page this fetch did not cover, and carrying it would
    /// let the list grow with every reload.
    nonisolated static func merged(_ fetched: [Message], with shown: [Message]) -> [Message] {
        guard let oldest = fetched.first else { return shown }
        let known = Set(fetched.map(\.id))
        let missed = shown.filter { !known.contains($0.id) && !Message.before($0, oldest) }
        return Message.ordered(fetched + missed)
    }

    /// The only way messages reach the screen, so the order cannot depend on
    /// which source got here first.
    private func show(_ next: [Message]) {
        let ordered = threaded ? Message.threaded(next) : Message.ordered(next)
        // A reload usually finds exactly what is already on screen. Assigning
        // it anyway rebuilds every row for no change.
        guard ordered != messages else { return }
        messages = ordered
        peek(ordered)
        Timing.mark("shown \(ordered.count)")
    }

    /// Reads the chats at the top of the list into the cache, so the first open
    /// of one is as quick as a second.
    ///
    /// Background priority and a process each: an open the user asked for runs
    /// its own fetch beside these and never waits on them.
    func prefetch(_ ids: [Chat.ID]) {
        let wanted = ids.prefix(Self.prefetched).filter { cache[$0] == nil && $0 != chat }
        guard !wanted.isEmpty else { return }
        let mine = me
        prefetching?.cancel()
        prefetching = Task(priority: .background) { [weak self] in
            await Timing.step("prefetch, \(wanted.count) chats") {
                await withTaskGroup(of: (Chat.ID, [Message])?.self) { group in
                    var queue = wanted[...]
                    func next() {
                        guard let id = queue.popFirst() else { return }
                        group.addTask(priority: .background) {
                            guard let read = try? await Self.read(id, me: mine) else { return nil }
                            return (id, read)
                        }
                    }
                    for _ in 0..<Self.prefetchAtOnce { next() }
                    for await done in group {
                        next()
                        guard let self, let (id, read) = done else { continue }
                        // Never over a chat opened since: that read is fresher.
                        guard self.cache[id] == nil else { continue }
                        self.keep(read, for: id)
                    }
                }
            }
        }
    }

    /// How many chats to read ahead. A chat not read yet opens on the skeleton
    /// for the 1.2 to 1.7s a fetch takes, and three left most of the list there.
    private static let prefetched = 10

    /// How many of those fetches run together, so launch is not ten processes.
    private static let prefetchAtOnce = 3

    /// One conversation, off the main actor: this runs a process, decodes sixty
    /// messages and parses their HTML. Parsing here rather than at the call
    /// site is main-thread time the window spends drawing instead.
    private nonisolated static func read(_ chat: Chat.ID, me: String?) async throws -> [Message] {
        let rows = try await CLI.json(
            [FetchedMessage].self, ["chats", "messages", chat, "--limit", String(depth)]
        )
        return Message.ordered(rows.filter { !deleted($0) }.map { convert($0, me: me) })
    }

    /// Holds a chat's messages for the next time it is opened, dropping the
    /// chat nobody has looked at for longest once the cache is full.
    private func keep(_ messages: [Message], for chat: Chat.ID) {
        cache[chat] = messages
        recent.removeAll { $0 == chat }
        recent.append(chat)
        while recent.count > Self.remembered {
            cache.removeValue(forKey: recent.removeFirst())
        }
    }

    func apply(_ event: StreamEvent) {
        guard event.chat == chat else {
            remember(event)
            return
        }
        switch event {
        case .message where threaded:
            // A pushed message does not say which post it answers, so the
            // channel is read again rather than guessed at. A burst of posts
            // waits for the read already running, then gets one more.
            if loading { rereadOwed = true } else { Task { await reread() } }
        case .message(let post):
            // A delete arrives as a message of its own, emptied, as well as an
            // update. Appending that puts back the row just taken away, and the
            // update behind it takes it away again — the message blinks.
            Self.deletes(post) ? drop(post.id) : append(post)
        case .messageUpdate(let post):
            update(post)
        case .typing(_, let from, let fromMRI):
            guard let who = Self.typist(
                name: from, mri: fromMRI, me: me, names: names, people: people, direct: direct
            ) else { break }
            typing = who
            typingUntil = Date().addingTimeInterval(Self.typingLifetime)
        case .read(_, let by, let upTo):
            // Only someone else's marker. Your own moving on another device
            // says nothing about whether they have seen your message.
            guard direct, by != me, upTo > readUpTo else { break }
            readUpTo = upTo
        case .unread, .loss, .presence:
            break
        }
    }

    /// A message for a chat that is not on screen. It goes into that chat's
    /// cache, so opening it later paints what is true now.
    ///
    /// Without this the cache is what the chat looked like when it was last
    /// read: opening it shows the conversation without the message you came to
    /// read, and then the message drops in when the fetch lands.
    ///
    /// Only a chat already read this session. One message is not a
    /// conversation, and a cache holding nothing else would paint a chat of one
    /// line before the fetch filled it in.
    private func remember(_ event: StreamEvent) {
        guard case .message(let post) = event, !Channel.isChannel(post.chat),
              let known = cache[post.chat]
        else { return }
        // A delete reaches a chat off screen the same way, and the cache is what
        // that chat paints from next time it is opened.
        guard !Self.deletes(post) else {
            keep(known.filter { $0.id != post.id }, for: post.chat)
            return
        }
        guard let next = Self.appended(post, to: known, mine: post.fromMRI == me) else { return }
        keep(next, for: post.chat)
    }

    /// Who to name as typing, or nil when it is you on another device. Teams
    /// leaves the name off most frames, so it is looked up by MRI in the
    /// messages, then in the members, whose ids are the end of the MRI.
    nonisolated static func typist(
        name: String, mri: String, me: String?,
        names: [String: String], people: [Chat.Person], direct: Bool
    ) -> String? {
        if !mri.isEmpty, mri == me { return nil }
        if !name.isEmpty { return name }
        if !mri.isEmpty {
            if let known = names[mri] { return known }
            let id = mri.split(separator: ":").last.map(String.init) ?? mri
            if let person = people.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }),
               !person.name.isEmpty {
                return person.name
            }
        }
        if direct, people.count == 1, !people[0].name.isEmpty { return people[0].name }
        return "Someone"
    }

    /// Teams never says typing stopped, so the hint is given a life of its own.
    private static let typingLifetime: TimeInterval = 8

    func expireTyping() {
        guard let until = typingUntil, until <= Date() else { return }
        typing = nil
        typingUntil = nil
    }

    private func append(_ post: StreamEvent.Post) {
        typing = nil
        let mine = post.fromMRI == me
        guard let next = Self.appended(post, to: messages, mine: mine) else { return }
        show(next)
        // `--include-self` echoes your own messages back, so one of yours
        // retires the local copy rather than landing beside it.
        if mine { settle() }
        if let chat { keep(messages, for: chat) }
    }

    /// Where a pushed message goes. Nil when it is already on screen: the same
    /// message can arrive twice, once on the socket and once in a reload that
    /// raced it.
    ///
    /// Its place is its time, not its turn: a reconnect replays the backlog,
    /// and the socket is under no promise to hand it over oldest first.
    nonisolated static func appended(
        _ post: StreamEvent.Post, to messages: [Message], mine: Bool
    ) -> [Message]? {
        guard !messages.contains(where: { $0.id == post.id }) else { return nil }
        return Message.ordered(messages + [Message(
            id: post.id,
            author: post.from,
            authorMRI: post.fromMRI,
            at: post.at,
            blocks: blocks(of: post),
            mine: mine,
            files: post.files,
            editable: mine && RichText.editable(post.html) ? post.html : nil
        )])
    }

    /// An edit or a reaction landing on a message already on screen. Matched by
    /// id, so it rewrites in place rather than appearing as a new message.
    ///
    /// The event says which message changed but not how, so the reactions are
    /// read back either way.
    ///
    /// A reaction arrives as an update carrying the message's own text, so the
    /// words have to be compared: marking the message "edited" for a reaction
    /// says someone rewrote it when nobody did.
    /// Takes a message off screen, wherever the news came from. Nothing to do
    /// when it was never there: your own delete has already removed it.
    private func drop(_ id: Message.ID) {
        forgetEdit(of: id)
        guard let at = messages.firstIndex(where: { $0.id == id }) else { return }
        messages.remove(at: at)
        if let chat { keep(messages, for: chat) }
    }

    private func update(_ post: StreamEvent.Post) {
        // Someone deleting, here or on their phone. Before the lookup below,
        // which would give up on a message this window has already dropped.
        if Self.deletes(post) {
            drop(post.id)
            return
        }
        guard let at = messages.firstIndex(where: { $0.id == post.id }) else { return }
        let next = Self.updated(messages[at], by: post)
        if next != messages[at] {
            messages[at] = next
            if let chat { keep(messages, for: chat) }
        }
        refreshReactions(of: post.id)
    }

    /// The message once an update has landed. Pictures and files are compared
    /// apart from the words: one can be added once its upload is done, and that
    /// is not someone rewriting the message.
    nonisolated static func updated(_ message: Message, by post: StreamEvent.Post) -> Message {
        var next = message
        let blocks = blocks(of: post)
        let pictures = HTMLBlock.pictures(in: blocks)
        if rewrites(post.text, of: message) {
            next.blocks = blocks
            next.edited = true
        } else if !post.html.isEmpty, pictures.count >= HTMLBlock.pictures(in: message.blocks).count {
            // The same words in bold, or a picture that has finished uploading.
            next.blocks = blocks
        }
        if !post.files.isEmpty { next.files = post.files }
        if message.mine, next.blocks != message.blocks {
            next.editable = RichText.editable(post.html) ? post.html : nil
        }
        return next
    }

    /// What a pushed message draws as. The HTML is the same shape a fetched
    /// message carries, so a quoted reply renders the same on both paths; the
    /// flattened text runs the quote's author into the line below it.
    nonisolated static func blocks(of post: StreamEvent.Post) -> [HTMLBlock] {
        post.html.isEmpty ? HTMLText.plain(post.text) : HTMLText.render(post.html)
    }

    /// Whether this update is a deletion.
    ///
    /// A CLI older than 0.7.14 does not say, so a message with nothing left in
    /// it counts too. One holding only a file has no words, and is not that.
    nonisolated static func deletes(_ post: StreamEvent.Post) -> Bool {
        post.deleted || (blocks(of: post).isEmpty && post.files.isEmpty)
    }

    /// Whether an update's text is a new version of the message, rather than
    /// the same words coming back around a reaction.
    nonisolated static func rewrites(_ text: String, of message: Message) -> Bool {
        !text.isEmpty && words(text) != words(message.blocks)
    }

    /// Reactions being read back, and those waiting their turn. A busy message
    /// can update several times a second, and each read is a process.
    private var refreshing = Backlog<Message.ID>(limit: Conversation.refreshAtOnce)
    private var queuedRefresh: Set<Message.ID> = []

    /// Two at a time. A read is one process and one small fetch, and nothing on
    /// screen is waiting for it.
    private static let refreshAtOnce = 2

    /// Reads one message's reactions back from Teams.
    ///
    /// One in flight per message: a burst of updates on the same message is one
    /// read, and the last state wins because the read follows the burst.
    func refreshReactions(of id: Message.ID) {
        guard queuedRefresh.insert(id).inserted else { return }
        refreshing.add(id)
        startRefreshing()
    }

    private func startRefreshing() {
        while let id = refreshing.next() {
            Task { [weak self] in await self?.readReactions(of: id) }
        }
    }

    private func readReactions(of id: Message.ID) async {
        defer {
            queuedRefresh.remove(id)
            refreshing.finished()
            startRefreshing()
        }
        guard let chat else { return }
        guard let rows = try? await Self.reactions(of: id, in: chat) else { return }
        // The chat may have changed while the read was out.
        guard chat == self.chat else { return }
        apply(Reaction.from(rows, me: me), to: id)
    }

    /// Off the main actor: this runs a process and a round trip.
    private nonisolated static func reactions(
        of id: Message.ID, in chat: Chat.ID
    ) async throws -> [ReactionRow] {
        try await CLI.json([ReactionRow].self, ["chats", "reactions", chat, "--message-id", id])
    }

    private func apply(_ reactions: [Reaction], to id: Message.ID) {
        guard let at = messages.firstIndex(where: { $0.id == id }) else { return }
        guard messages[at].reactions != reactions else { return }
        messages[at].reactions = reactions
        Emotes.shared.remember(reactions.map(\.key))
        if let chat { keep(messages, for: chat) }
    }

    /// Names for the MRIs on screen, so a reaction can say who left it. Built
    /// from the messages themselves: everyone who reacted in a chat has almost
    /// always spoken in it, and asking Graph per person would be a process each.
    var names: [String: String] {
        var found: [String: String] = [:]
        for message in messages where !message.author.isEmpty {
            found[message.authorMRI] = message.author
        }
        if let me { found[me] = "You" }
        return found
    }

    /// Adds your reaction, or takes it back when it is already yours.
    ///
    /// The chip moves at once and Teams is told afterwards: a reaction is a
    /// click, and waiting a round trip to see it makes the window feel broken.
    func react(to id: Message.ID, key: String) async {
        guard let chat, let at = messages.firstIndex(where: { $0.id == id }) else { return }
        let before = messages[at].reactions
        let remove = before.first { $0.key == key }?.mine ?? false
        messages[at].reactions = Self.toggled(before, key: key, me: me, remove: remove)
        Emotes.shared.remember([key])

        var arguments = ["chats", "react", chat, key, "--message-id", id]
        if remove { arguments.append("--remove") }
        do {
            _ = try await CLI.run(arguments)
        } catch {
            // Put it back rather than show a reaction Teams never took.
            if let now = messages.firstIndex(where: { $0.id == id }) {
                messages[now].reactions = before
            }
            self.error = error.localizedDescription
            return
        }
        // What Teams stored, which is also everyone else's reactions arriving
        // since. The optimistic chip is replaced by the real one.
        refreshReactions(of: id)
    }

    /// Whether a message can be deleted: yours, and still on screen. Teams
    /// refuses anyone else's, and the window should not offer what it cannot do.
    nonisolated static func deletable(_ id: Message.ID, in messages: [Message]) -> Bool {
        messages.first { $0.id == id }?.mine == true
    }

    /// Deletes one of your own messages.
    ///
    /// The row goes at once and Teams is told afterwards, the way a reaction
    /// does. A delete that failed puts the message back: leaving a hole where
    /// something you wrote is still on everyone else's screen is the worse lie.
    func remove(_ id: Message.ID) async {
        guard let chat, Self.deletable(id, in: messages) else { return }
        guard let at = messages.firstIndex(where: { $0.id == id }) else { return }
        let gone = messages.remove(at: at)
        forgetEdit(of: id)
        keep(messages, for: chat)
        do {
            _ = try await CLI.run(["chats", "delete", chat, id])
        } catch {
            messages = Message.ordered(messages + [gone])
            keep(messages, for: chat)
            self.error = error.localizedDescription
        }
    }

    /// The reactions after your click, before Teams has been told.
    nonisolated static func toggled(
        _ reactions: [Reaction], key: String, me: String?, remove: Bool
    ) -> [Reaction] {
        guard let me else { return reactions }
        var next = reactions
        if let at = next.firstIndex(where: { $0.key == key }) {
            if remove {
                next[at].who.removeAll { $0 == me }
                next[at].mine = false
                if next[at].who.isEmpty { next.remove(at: at) }
            } else if !next[at].mine {
                next[at].who.append(me)
                next[at].mine = true
            }
        } else if !remove {
            next.append(Reaction(key: key, who: [me], mine: true))
        }
        return next
    }

    /// Downloads an attachment and shows it in Finder.
    ///
    /// Never opens it: a document out of a chat is not something to run on a
    /// double click, and Finder is where you decide what to do with it.
    func reveal(_ file: Attachment) async {
        guard let chat, downloads[file.id] != .working else { return }
        downloads[file.id] = .working
        let target: URL
        do {
            target = try await fetched(file, of: chat)
        } catch {
            downloads[file.id] = .failed(error.localizedDescription)
            return
        }
        downloads[file.id] = nil
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    /// Downloads each .eml on screen once and reads its headers, so the row
    /// can show the email rather than a file name. A failure leaves the chip.
    private func peek(_ shown: [Message]) {
        guard let chat else { return }
        for file in shown.flatMap(\.files) where file.isEmail
            && emails[file.id] == nil && !peeking.contains(file.id) {
            peeking.insert(file.id)
            Task {
                guard let target = try? await fetched(file, of: chat),
                      let email = await Self.readEmail(at: target)
                else { return }
                emails[file.id] = email
            }
        }
    }

    private nonisolated static func readEmail(at target: URL) async -> Email? {
        (try? Data(contentsOf: target)).flatMap(EML.parse)
    }

    /// Opens a shared email in Mail, where it reads as it was sent.
    func openEmail(_ file: Attachment) async {
        guard let chat, downloads[file.id] != .working else { return }
        downloads[file.id] = .working
        let target: URL
        do {
            target = try await fetched(file, of: chat)
        } catch {
            downloads[file.id] = .failed(error.localizedDescription)
            return
        }
        downloads[file.id] = nil
        NSWorkspace.shared.open(target)
    }

    /// Fetches in flight, so a click during the automatic .eml fetch waits for
    /// it: a second fetch would take the half-written file as complete.
    private var fetching: [Attachment.ID: Task<Void, Error>] = [:]

    private func fetched(_ file: Attachment, of chat: Chat.ID) async throws -> URL {
        let target = Self.target(of: file)
        let task: Task<Void, Error>
        if let running = fetching[file.id] {
            task = running
        } else {
            task = Task {
                try await Self.fetch(file, of: chat, into: target.deletingLastPathComponent(), as: target)
            }
            fetching[file.id] = task
        }
        defer { if fetching[file.id] == task { fetching[file.id] = nil } }
        try await task.value
        return target
    }

    /// Both halves come out of the message, and a path is joined here, so
    /// neither may carry a separator or a `..` out of the temp directory.
    private nonisolated static func target(of file: Attachment) -> URL {
        downloadFolder.appending(path: safe(file.id)).appending(path: safe(file.name))
    }

    /// The attachment's bytes, off the main actor. The same one opened twice is
    /// fetched once.
    private nonisolated static func fetch(
        _ file: Attachment, of chat: Chat.ID, into folder: URL, as target: URL
    ) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cached = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard cached == 0 else { return }
        _ = try await CLI.run(
            ["chats", "download-file", chat, file.source, "--output", target.path]
        )
    }

    /// Cleared out of the temp directory by the system, not by the app.
    private nonisolated static let downloadFolder = FileManager.default.temporaryDirectory
        .appending(path: "squads-mac-files")

    /// One path component, whatever the message called it. `appending(path:)`
    /// resolves nothing, so a name of its own choosing would otherwise write
    /// wherever it liked.
    nonisolated static func safe(_ name: String) -> String {
        let flattened = String(name.map { $0 == "/" || $0 == ":" || $0 == "\0" ? "-" : $0 })
        let trimmed = flattened.drop { $0 == "." || $0 == " " }
        return trimmed.isEmpty ? "file" : String(trimmed)
    }

    /// Answers a message. The composer shows what it is answering until it
    /// goes out, or until you take it back.
    func reply(to id: Message.ID) {
        guard let message = messages.first(where: { $0.id == id }) else { return }
        editing = nil
        replying = ReplyTarget(
            id: id,
            author: message.mine ? myName : message.author,
            preview: Self.preview(of: message)
        )
    }

    /// Escape, or the cross on the bar: the box goes back to a new message.
    func cancel() {
        replying = nil
        editing = nil
    }

    /// Puts one of your messages in the box to be rewritten.
    func edit(_ id: Message.ID) {
        guard !threaded, let message = messages.first(where: { $0.id == id }),
              let html = message.editable
        else { return }
        replying = nil
        let text = RichText(html: html)
        editing = EditTarget(
            id: id, preview: Self.preview(of: message), text: text, pictures: text.sentPictures
        )
    }

    /// The up arrow in an empty box. False when there is nothing to edit.
    func editLast() -> Bool {
        // One still on its way has no id yet, and the message before it is not
        // the one you mean.
        guard editing == nil, replying == nil, !pending.contains(where: { $0.failure == nil }),
              let id = Self.lastEditable(in: messages)
        else { return false }
        edit(id)
        return true
    }

    nonisolated static func lastEditable(in messages: [Message]) -> Message.ID? {
        messages.last { $0.editable != nil }?.id
    }

    /// Holds a half-written edit while the composer is off screen.
    func holdEdit(_ typed: RichText) {
        editing?.text = typed
    }

    func retryEdit() {
        guard let failed = failedEdit, failed.chat == chat else { return }
        failedEdit = nil
        replying = nil
        editing = failed.target
    }

    func dismissFailedEdit() {
        failedEdit = nil
    }

    /// A deleted message has nothing left to edit, or to try again.
    private func forgetEdit(of id: Message.ID) {
        if editing?.id == id { editing = nil }
        if failedEdit?.target.id == id { failedEdit = nil }
    }

    /// Saves the edit in the box. The row changes at once and Teams is told
    /// afterwards; one it refused goes back to what it said before.
    func saveEdit(_ typed: RichText) async {
        let html = typed.html
        guard !html.isEmpty, let chat, var target = editing else { return }
        editing = nil
        let left = typed.sentPictures
        let removing = target.pictures.contains { !left.contains($0) }
        // These words replace the ones that failed.
        if failedEdit?.target.id == target.id { failedEdit = nil }
        // A long edit can outlive its row: a refetch only goes back so far.
        var row: (before: Message, after: Message)?
        if let at = messages.firstIndex(where: { $0.id == target.id }) {
            let before = messages[at]
            // Compared as the box writes it: Teams words the same thing another way.
            guard html != before.editable.map({ RichText(html: $0).html }) else { return }
            let after = Self.rewritten(before, as: html, removing: removing)
            messages[at] = after
            keep(messages, for: chat)
            row = (before, after)
        }
        do {
            _ = try await CLI.run(
                ["chats", "edit", chat, target.id, "--stdin", "--html"]
                    + (removing ? ["--remove-images"] : []),
                input: html
            )
        } catch {
            if let row { restore(row.before, over: row.after, in: chat) }
            target.text = typed
            failedEdit = FailedEdit(chat: chat, target: target, reason: error.localizedDescription)
            return
        }
        // Only the fetched copy has the mentions and pictures as Teams stored them.
        guard chat == self.chat else { return }
        await reload()
    }

    /// Takes back the words of an edit, unless something newer replaced them.
    private func restore(_ before: Message, over after: Message, in chat: Chat.ID) {
        guard var shown = chat == self.chat ? messages : cache[chat],
              let at = shown.firstIndex(where: { $0.id == before.id }),
              shown[at].blocks == after.blocks
        else { return }
        shown[at].blocks = before.blocks
        shown[at].edited = before.edited
        shown[at].editable = before.editable
        if chat == self.chat { messages = shown }
        cache[chat] = shown
    }

    /// A message with new words. Its quote, and an image the box could not
    /// hold, go where the CLI leaves them: on the side of the text they were on.
    nonisolated static func rewritten(
        _ message: Message, as html: String, removing: Bool = false
    ) -> Message {
        let words = HTMLText.render(html)
        let placed = HTMLBlock.pictures(in: words)
        func kept(_ block: HTMLBlock) -> Bool {
            if case .image(let picture) = block.kind { return !removing && !placed.contains(picture) }
            return block.isKeptByEdit
        }
        let before = message.blocks.prefix { $0.isKeptByEdit }
        let after = message.blocks.dropFirst(before.count)
        let blocks = before.filter(kept) + words + after.filter(kept)
        var next = message
        next.blocks = HTMLText.numbered(blocks)
        next.edited = true
        next.editable = html
        return next
    }

    /// One line of a message, for the bar above the box. Long enough to know
    /// which message it is, short enough not to become the message itself.
    nonisolated static func preview(of message: Message) -> String {
        let words = Self.ownWords(message.blocks)
        let line = words.split(whereSeparator: \.isNewline).first.map(String.init) ?? words
        let tidy = line.trimmingCharacters(in: .whitespaces)
        if tidy.isEmpty { return message.files.first?.name ?? "Attachment" }
        guard tidy.count > Self.previewLength else { return tidy }
        return tidy.prefix(Self.previewLength).trimmingCharacters(in: .whitespaces) + "…"
    }

    private nonisolated static let previewLength = 90

    /// What a message says, with its own quotes and pictures left out: the bar
    /// is for telling one message from another, not for reading it again.
    nonisolated static func ownWords(_ blocks: [HTMLBlock]) -> String {
        blocks.compactMap { block in
            switch block.kind {
            case .paragraph(let runs), .bullet(let runs), .numbered(_, let runs):
                return runs.map(\.body).joined()
            case .code(let source):
                return source
            case .card(let inner):
                return ownWords(inner)
            case .table(let rows):
                return rows.joined().map { ownWords($0.blocks) }.joined(separator: " ")
            case .quote, .image, .gap:
                return nil
            }
        }
        .joined(separator: " ")
    }

    /// An edit cannot add an image or a file.
    var takesFiles: Bool { chat != nil && !threaded && editing == nil }

    /// The files in the box. An edit borrows the box, so it shows none.
    var files: [Attachment] { takesFiles ? chat.flatMap { attached[$0] } ?? [] : [] }

    func attach(_ urls: [URL]) {
        guard takesFiles, let chat else { return }
        attached[chat, default: []] += urls.map {
            Attachment(id: UUID().uuidString, name: $0.lastPathComponent, kind: $0.pathExtension, source: $0.path)
        }
    }

    func detach(_ id: Attachment.ID) {
        guard let chat else { return }
        attached[chat]?.removeAll { $0.id == id }
    }

    /// Puts the message on screen, then sends it. The window never waits on the
    /// network to show what you typed.
    func send(_ typed: RichText) async {
        let html = typed.html
        let files = files
        guard !html.isEmpty || !files.isEmpty, let chat else { return }
        let pictures = typed.pictures
        pictures.forEach(Pictures.shared.hold)
        var entry = Pending(chat: chat, text: typed.plain, html: html, at: Date(), pictures: pictures)
        // The CLI takes no file in a reply, so the files follow it.
        var after: Pending?
        if let replying, !html.isEmpty {
            entry.replyTo = replying.id
            if !files.isEmpty { after = Pending(chat: chat, text: "", at: Date(), files: files) }
        } else {
            entry.files = files
        }
        let others = Set(messages.map(\.id))
        entry.others = others
        after?.others = others
        replying = nil
        if !files.isEmpty { attached[chat] = nil }
        outbox.append(entry)
        if let after { outbox.append(after) }
        onSend?(chat)
        await inTurn(chat) {
            await self.deliver(entry.id)
            guard let after else { return }
            // Without the reply, nobody would know what the files are for.
            if let why = self.outbox.first(where: { $0.id == entry.id })?.failure {
                guard let at = self.outbox.firstIndex(where: { $0.id == after.id }) else { return }
                self.outbox[at].failure = why
                return
            }
            await self.deliver(after.id)
        }
        await refetch(chat)
    }

    /// What the next send of each chat waits on. It ends with the send before
    /// it, or once that one has had its time: the CLI never gives up by itself.
    private var turns: [Chat.ID: Task<Void, Never>] = [:]
    /// How long a send may hold back the next one.
    var patience: Duration = .seconds(120)

    /// One send at a time in a chat, or a short text overtakes the image sent
    /// just before it. One that fails does not hold back the rest.
    private func inTurn(_ chat: Chat.ID, _ send: () async -> Void) async {
        let last = turns[chat]
        let patience = patience
        let turn = Task {
            await last?.value
            try? await Task.sleep(for: patience)
        }
        turns[chat] = turn
        await last?.value
        await send()
        turn.cancel()
        if turns[chat] == turn { turns[chat] = nil }
    }

    /// The echo can be slower than the send call, and only the fetched copy
    /// carries the HTML Teams stored. Nothing to refetch if you have moved on:
    /// opening that chat again reloads it anyway.
    private func refetch(_ chat: Chat.ID) async {
        guard chat == self.chat else { return }
        await reload()
    }

    /// Sends a message that failed the first time, from the copy still on screen.
    func retry(_ id: Pending.ID) async {
        guard let at = outbox.firstIndex(where: { $0.id == id }) else { return }
        outbox[at].failure = nil
        let chat = outbox[at].chat
        await inTurn(chat) { await self.deliver(id) }
        await refetch(chat)
    }

    /// Throws away a message that failed. Only ever called from the button next
    /// to it, so nothing the user typed disappears on its own.
    func discard(_ id: Pending.ID) {
        outbox.removeAll { $0.id == id }
    }

    private func deliver(_ id: Pending.ID) async {
        guard let at = outbox.firstIndex(where: { $0.id == id }) else { return }
        let chat = outbox[at].chat
        let body = OutgoingPicture.numbered(outbox[at].html, outbox[at].pictures)
        let answering = outbox[at].replyTo
        let pictures = outbox[at].pictures.map(\.data)
        let attachments = outbox[at].files.flatMap { ["--attachment", $0.source] }
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "squads-mac-outgoing").appending(path: id.uuidString)
        defer { if !pictures.isEmpty { try? FileManager.default.removeItem(at: folder) } }
        do {
            let files = pictures.isEmpty ? [] : try await Task.detached {
                try OutgoingPicture.write(pictures, in: folder)
            }.value
            let images = files.flatMap { ["--image", $0] }
            // `--html` because the CLI's own escaping puts every line in one
            // paragraph, where the line breaks render as spaces.
            if let answering {
                // `reply` takes no stdin, so the body goes as an argument.
                _ = try await CLI.run(
                    ["chats", "reply", chat, "--message-id", answering, "--html", body] + images
                )
            } else {
                _ = try await CLI.run(
                    ["chats", "send", chat, "--stdin", "--html"] + images + attachments, input: body
                )
            }
        } catch {
            guard let at = outbox.firstIndex(where: { $0.id == id }) else { return }
            outbox[at].failure = error.localizedDescription
        }
    }

    /// Drops the local copy of a message once the real one is on screen.
    private func settle() {
        let done = Self.matches(pending, in: messages)
        guard !done.isEmpty else { return }
        outbox.removeAll { done[$0.id] != nil }
        for at in outbox.indices where outbox[at].chat == chat {
            outbox[at].others.formUnion(done.values)
        }
    }

    /// Which local copies the messages on screen have replaced.
    ///
    /// Matched on their text: `chats send` prints a success line, not the id it
    /// was given, so there is no id to match on until the CLI hands one back.
    nonisolated static func settled(_ outbox: [Pending], by messages: [Message]) -> Set<Pending.ID> {
        Set(matches(outbox, in: messages).keys)
    }

    /// Each of those copies, with the message that replaced it.
    private nonisolated static func matches(
        _ outbox: [Pending], in messages: [Message]
    ) -> [Pending.ID: Message.ID] {
        // One real message retires one local copy, so sending the same words
        // twice does not make the second copy disappear with the first.
        var taken: Set<Message.ID> = []
        var done: [Pending.ID: Message.ID] = [:]
        for entry in outbox where entry.failure == nil {
            guard let match = messages.first(where: { message in
                message.mine
                    && !taken.contains(message.id)
                    && !entry.others.contains(message.id)
                    && message.at >= entry.at.addingTimeInterval(-Self.slack)
                    // Its own words only: a reply's HTML opens with the
                    // message it answers, and the copy on screen never held it.
                    && Self.words(Self.ownWords(message.blocks)) == Self.words(Self.ownWords(entry.blocks))
                    // Images or files alone have no words to tell them by.
                    && (entry.files.isEmpty || message.files.count == entry.files.count)
                    && Self.shows(message, entry.pictures.count)
            }) else { continue }
            taken.insert(match.id)
            done[entry.id] = match.id
        }
        return done
    }

    /// Whether a message shows this many images of its own, quoted ones aside.
    private nonisolated static func shows(_ message: Message, _ count: Int) -> Bool {
        guard count > 0 else { return true }
        func own(_ blocks: [HTMLBlock]) -> Int {
            blocks.reduce(0) { sum, block in
                switch block.kind {
                case .image: sum + 1
                case .card(let inner): sum + own(inner)
                default: sum
                }
            }
        }
        return own(message.blocks) == count
    }

    /// How far the clock on a sent message may differ from ours.
    private nonisolated static let slack: TimeInterval = 120

    /// The words of a message, with every kind of whitespace flattened, so the
    /// text typed here and the HTML Teams stored compare equal.
    nonisolated static func words(_ blocks: [HTMLBlock]) -> String {
        words(blocks.map(text(of:)).joined(separator: " "))
    }

    nonisolated static func words(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private nonisolated static func text(of block: HTMLBlock) -> String {
        switch block.kind {
        case .paragraph(let runs), .bullet(let runs), .numbered(_, let runs):
            return runs.map(\.body).joined()
        case .code(let source):
            return source
        case .table(let rows):
            return rows.joined().flatMap(\.blocks).map(text(of:)).joined(separator: " ")
        case .quote(let author, let quoted):
            return ([author] + quoted.map(text(of:))).joined(separator: " ")
        case .card(let inner):
            return inner.map(text(of:)).joined(separator: " ")
        case .image, .gap:
            return ""
        }
    }

    /// Whether Teams has deleted this message.
    ///
    /// Deleting does not take it out of the thread. It stays, emptied, with the
    /// time it went, so a fetch after a delete draws a row carrying a name, a
    /// timestamp and nothing at all underneath.
    nonisolated static func deleted(_ raw: FetchedMessage) -> Bool {
        (raw.properties?.deletetime ?? 0) > 0
    }

    nonisolated static func convert(_ raw: FetchedMessage, me: String?) -> Message {
        // Older CLI builds leave `composeTime` null, and the id carries the same
        // millisecond, so a row without either is the only one left guessing.
        let when = raw.composeTime ?? raw.originalArrivalTime ?? ""
        let mine = raw.from != nil && raw.from == me
        let typed = ["RichText/Html", "Text"].contains(raw.messageType ?? "Text")
        return Message(
            id: raw.id,
            author: raw.imDisplayName ?? "",
            authorMRI: raw.from ?? "",
            at: Timestamp.parse(when) ?? Timestamp.inMessageID(raw.id) ?? Date(),
            blocks: HTMLText.render(raw.content ?? ""),
            mine: mine,
            files: (raw.properties?.files ?? []).compactMap(Attachment.init),
            edited: (raw.properties?.edittime ?? 0) > 0,
            editable: mine && typed && RichText.editable(raw.content ?? "") ? raw.content : nil,
            reactions: Reaction.from(raw.properties?.emotions, me: me),
            thread: raw.thread
        )
    }
}
