import Combine
import Foundation

/// One line of `squads-cli watch --push --json --events all`.
///
/// The CLI strips HTML out of `content` on this stream, so a message arriving
/// live is plain text — unlike the same message fetched from `chats messages`.
enum StreamEvent: Sendable, Equatable {
    case message(Post)
    case messageUpdate(Post)
    /// `fromMRI` is empty from a CLI older than 0.7.8.
    case typing(chat: String, from: String, fromMRI: String)
    /// Someone moved their read marker. `by` is the MRI of whoever did, which
    /// is what tells your own read on another device from a colleague's, and
    /// `upTo` is the newest message id they have now seen.
    case read(chat: String, by: String, upTo: Int64)
    /// Your own read state for a chat changed, on this device or another.
    /// The only event on the stream that speaks for you.
    case unread(chat: String, unread: Bool)
    /// The push socket dropped events. Anything on screen may be behind.
    case loss
    case presence(user: String, availability: String)

    struct Post: Sendable, Equatable {
        var chat: String
        var id: String
        var from: String
        var fromMRI: String
        var at: Date
        var text: String
        /// The message as Teams sent it. Empty from a CLI older than 0.6.0,
        /// and the plain `text` is all there is to draw then.
        var html: String = ""
        /// Empty from a CLI older than 0.7.14, which also keeps back a message
        /// that is only a file or a picture.
        var files: [Attachment] = []
        var deleted = false
    }

    /// The chat the event belongs to. Presence and loss are account-wide.
    var chat: String? {
        switch self {
        case .message(let post), .messageUpdate(let post): return post.chat
        case .typing(let chat, _, _), .read(let chat, _, _), .unread(let chat, _): return chat
        case .loss, .presence: return nil
        }
    }

    /// Decodes one stdout line. Returns nil for anything that is not an event:
    /// the CLI also puts tracing warnings on stdout.
    static func decode(_ line: String) -> StreamEvent? {
        guard let data = line.data(using: .utf8),
              let raw = try? JSONDecoder().decode(Line.self, from: data)
        else { return nil }

        switch raw.event {
        case "message":
            return post(raw).map(StreamEvent.message)
        case "message_update":
            return post(raw).map(StreamEvent.messageUpdate)
        case "typing":
            guard let chat = raw.chat_id else { return nil }
            return .typing(chat: chat, from: raw.from ?? "", fromMRI: raw.from_mri ?? "")
        case "read":
            guard let chat = raw.chat_id else { return nil }
            // Zero from a CLI older than 0.7.0, and from a frame Teams sent
            // with no horizon in it. Both mean "they read something".
            return .read(
                chat: chat,
                by: raw.from_mri ?? "",
                upTo: raw.read_upto.flatMap(Int64.init) ?? 0
            )
        case "unread":
            guard let chat = raw.chat_id, let unread = raw.unread else { return nil }
            return .unread(chat: chat, unread: unread)
        case "message_loss":
            return .loss
        case "presence":
            guard let user = raw.user_id else { return nil }
            return .presence(user: user, availability: raw.availability ?? "")
        default:
            return nil
        }
    }

    private static func post(_ raw: Line) -> Post? {
        guard let chat = raw.chat_id, let id = raw.message_id else { return nil }
        return Post(
            chat: chat,
            id: id,
            from: raw.from ?? "",
            fromMRI: raw.from_mri ?? "",
            // The id before the line's own `time`: one is when Teams took the
            // message, the other is when the CLI happened to print it.
            at: Timestamp.inMessageID(id) ?? raw.time.flatMap(Timestamp.parse) ?? Date(),
            text: raw.content ?? "",
            html: raw.content_html ?? "",
            files: (raw.files ?? []).compactMap(Attachment.init),
            deleted: raw.deleted ?? false
        )
    }

    /// The union of every event shape the CLI emits. Only `event` is always there.
    private struct Line: Decodable {
        let event: String
        let chat_id: String?
        let message_id: String?
        let from: String?
        let from_mri: String?
        let content: String?
        let content_html: String?
        let files: [FetchedMessage.File]?
        let deleted: Bool?
        let unread: Bool?
        let read_upto: String?
        let time: String?
        let user_id: String?
        let availability: String?
    }
}

/// Holds the one long-lived `watch` process and republishes what it prints.
///
/// The CLI reconnects its own websocket, but nothing puts the process back if
/// it dies, so this supervises it: restart on exit, backing off when the
/// restarts are immediate rather than spinning on a binary that cannot run.
@MainActor
final class Stream: ObservableObject {
    enum Status: Equatable {
        case idle
        case connecting
        case live
        /// The process died and the next attempt is this many seconds away.
        case waiting(Int)
        /// Nothing will be retried. Only the binary being missing gets here.
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    /// When the last event of any kind arrived, so the window can say the
    /// stream is alive even on a quiet afternoon.
    @Published private(set) var lastEventAt: Date?
    @Published private(set) var lost = false

    /// Every decoded event. A subject rather than a `@Published` value: two
    /// events landing in the same tick must both be delivered, not coalesced.
    let events = PassthroughSubject<StreamEvent, Never>()

    private var supervisor: Task<Void, Never>?
    private var process: Process?

    /// A session shorter than this counts as a failure to start, not as a
    /// connection that later dropped.
    private nonisolated static let steady = Duration.seconds(20)

    func start() {
        guard supervisor == nil else { return }
        supervisor = Task { [weak self] in await self?.supervise() }
    }

    func stop() {
        supervisor?.cancel()
        supervisor = nil
        process?.terminate()
        process = nil
        status = .idle
    }

    /// Restart delay in seconds: 1, 2, 4, 8, 16, then 30 forever.
    nonisolated static func retryDelay(attempt: Int) -> Int {
        guard attempt > 1 else { return 1 }
        return min(30, 1 << min(attempt - 1, 5))
    }

    private func supervise() async {
        var attempt = 0
        while !Task.isCancelled {
            guard CLI.locate() != nil else {
                status = .failed(CLI.Failure.notFound.localizedDescription)
                return
            }
            status = .connecting
            let began = ContinuousClock.now
            await session()
            if Task.isCancelled { break }

            // A session that ran for a while was a working connection, so the
            // next one starts from the shortest pause again.
            attempt = began.duration(to: .now) >= Self.steady ? 1 : attempt + 1
            let delay = Self.retryDelay(attempt: attempt)
            status = .waiting(delay)
            try? await Task.sleep(for: .seconds(delay))
        }
    }

    /// Runs one `watch` process and returns when it has exited and everything
    /// it wrote has been read.
    private func session() async {
        guard let binary = CLI.locate() else { return }

        let process = Process()
        process.executableURL = binary
        // `--include-self` so a message sent from your phone moves the chat up
        // the list here too. `--report-activity` makes the watch one of your
        // Teams clients: with none connected, colleagues see you offline.
        process.arguments = [
            "watch", "--push", "--json", "--events", "all", "--include-self", "--report-activity",
        ]
        process.environment = CLI.childEnvironment()

        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return
        }
        self.process = process
        status = .live

        let sink: @Sendable (StreamEvent) -> Void = { [weak self] event in
            Task { @MainActor in self?.publish(event) }
        }
        await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            Self.drain(out.fileHandleForReading, into: group, sink: sink)
            // `notify` takes a plain closure, which Swift would infer as
            // @MainActor here and then assert at runtime on a global queue.
            group.notify(queue: Self.watching) { @Sendable in
                process.waitUntilExit()
                resume.resume()
            }
        }

        self.process = nil
    }

    private func publish(_ event: StreamEvent) {
        lastEventAt = Date()
        if case .loss = event { lost = true }
        events.send(event)
    }

    /// The two threads a watch session holds for as long as it lasts: one on
    /// the pipe, one on the child. A queue of the app's own, because a thread of
    /// the shared pool held for a whole session is a thread nothing else can have.
    private nonisolated static let watching = DispatchQueue(
        label: "squads-mac.stream", attributes: .concurrent
    )

    /// Reads the process's stdout to end of file, so nothing written just
    /// before it exits is lost.
    private nonisolated static func drain(
        _ handle: FileHandle,
        into group: DispatchGroup,
        sink: @escaping @Sendable (StreamEvent) -> Void
    ) {
        group.enter()
        watching.async {
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                for line in takeLines(&buffer) {
                    guard let event = StreamEvent.decode(line) else { continue }
                    sink(event)
                }
            }
            group.leave()
        }
    }

    /// Complete lines at the front of the buffer, removed from it. A newline
    /// byte cannot appear inside a UTF-8 character, so splitting before
    /// decoding never cuts one in half.
    nonisolated static func takeLines(_ buffer: inout Data) -> [String] {
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if !line.isEmpty { lines.append(String(decoding: line, as: UTF8.self)) }
        }
        return lines
    }

    /// The stream is caught up again once the chat has been refetched.
    func clearLoss() { lost = false }
}
