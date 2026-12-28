import AppKit
import SwiftUI

/// The inline images of the messages on screen.
///
/// A Teams image needs an authenticated fetch, which only the CLI can do, so
/// each one costs a process. They are kept on disk and in memory: scrolling a
/// conversation redraws a message many times and must not fetch anything.
@MainActor
final class Pictures {
    static let shared = Pictures()

    enum State {
        case loading
        case ready(NSImage)
        case failed
    }

    /// One image, and nothing else. Its own object for the same reason the
    /// avatars have one: a store all of them watch costs a redraw per picture
    /// on screen for every picture that lands.
    @MainActor
    final class Slot: ObservableObject {
        @Published fileprivate(set) var state: State = .loading
    }

    private var slots: [String: Slot] = [:]

    /// Which keys have been asked for. A slot exists as soon as a view is
    /// built, so this is what says a fetch is already under way.
    private var asked: Set<String> = []

    /// Kept in the temp directory: the system clears it, and nothing here is
    /// worth keeping across a reboot.
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "squads-mac-images")

    /// Waiting their turn, so a chat full of pictures cannot run a process for
    /// every one of them at once.
    private var backlog = Backlog<Picture>(limit: atOnce)

    /// How many to fetch at a time. Each one is a process, a keychain lookup and
    /// a round trip, so this is the same handful the chat prefetch uses rather
    /// than however many a chat happens to hold.
    private static let atOnce = 3

    /// This picture's slot, made on first ask. Making one starts nothing: the
    /// fetch is queued by `want`, when the picture actually appears.
    func slot(of picture: Picture) -> Slot {
        if let slot = slots[picture.key] { return slot }
        let slot = Slot()
        slots[picture.key] = slot
        return slot
    }

    /// Queues the fetch, unless the picture is already here or on its way.
    func want(_ picture: Picture) {
        guard asked.insert(picture.key).inserted else { return }
        // A message can name an image nobody here is sending.
        guard picture.outgoing == nil else {
            slot(of: picture).state = .failed
            return
        }
        backlog.add(picture)
        start()
    }

    /// Shows an image of yours from the bytes in hand.
    func hold(_ picture: OutgoingPicture) {
        guard let shown = Picture(src: "cid:\(picture.id.uuidString)", alt: "image", width: nil, height: nil)
        else { return }
        asked.insert(shown.key)
        slot(of: shown).state = .ready(picture.image)
    }

    /// Starts as many as the limit allows, in the order they were asked for.
    private func start() {
        while let picture = backlog.next() {
            Task { [weak self] in await self?.fetch(picture) }
        }
    }

    private func fetch(_ picture: Picture) async {
        let file = folder.appending(path: picture.key)
        let source = picture.url.absoluteString
        let command = picture.chat.map { ["chats", "download-file", $0, source] }
            ?? ["chats", "download-image", source]
        let data = try? await Self.bytes(with: command, at: file)
        slot(of: picture).state = data.flatMap(NSImage.init(data:)).map(State.ready) ?? .failed
        landed += 1
        backlog.finished()
        start()
        // The burst is over, so the redraws it cost are worth a number.
        if backlog.running == 0, backlog.queued == 0 {
            Timing.tally("\(landed) pictures landed")
            landed = 0
        }
    }

    /// Pictures resolved since the last quiet moment, so a redraw count has a
    /// denominator.
    private var landed = 0

    /// The cached bytes, fetched first if they are not there yet. Off the main
    /// actor: this runs a process and reads a file.
    private nonisolated static func bytes(with command: [String], at file: URL) async throws -> Data {
        let manager = FileManager.default
        let cached = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if cached == 0 {
            try manager.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            _ = try await CLI.run(command + ["--output", file.path])
        }
        return try Data(contentsOf: file)
    }
}

/// What is being fetched and what is waiting for a turn.
///
/// Held apart from the fetching so the rule — never more than `limit` at once,
/// first asked for is first started — is a value that can be reasoned about.
/// Pictures and avatars each keep one, so neither can starve the other.
struct Backlog<Item> {
    let limit: Int
    private(set) var running = 0
    private var waiting: [Item] = []

    var queued: Int { waiting.count }

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    mutating func add(_ item: Item) {
        waiting.append(item)
    }

    /// The next one to start, or nil while the limit is reached or nothing is
    /// waiting. It takes a slot, so whoever starts it must report it finished.
    mutating func next() -> Item? {
        guard running < limit, !waiting.isEmpty else { return nil }
        running += 1
        return waiting.removeFirst()
    }

    mutating func finished() {
        running = max(0, running - 1)
    }
}

/// One inline image. Holds its place while it loads, and says what it was when
/// it cannot be fetched at all.
struct PictureView: View {
    let picture: Picture
    let theme: Theme
    /// Every picture of the message this one is in, so clicking opens the
    /// viewer on the right one with the others behind it.
    let album: [Picture]

    /// This picture alone. Watching the whole store is a redraw here every
    /// time any other picture on screen lands.
    @ObservedObject private var slot: Pictures.Slot

    /// Held in a class, not in state: the pointer crossing a picture must not
    /// lay the message list out.
    @State private var hand = Hand()

    @MainActor
    init(picture: Picture, theme: Theme, album: [Picture]) {
        self.picture = picture
        self.theme = theme
        self.album = album
        _slot = ObservedObject(wrappedValue: Pictures.shared.slot(of: picture))
    }

    /// Wide enough to read a screenshot, narrow enough to stay a message.
    private static let limit: CGFloat = 420

    var body: some View {
        let _ = Timing.drew("PictureView")
        content
            .onAppear { Pictures.shared.want(picture) }
    }

    @ViewBuilder
    private var content: some View {
        switch slot.state {
        case .ready(let image):
            // Drawn in the box the placeholder held, so nothing below it moves
            // when the bytes land. Only a message that declared no size can
            // change height here, and the scroll follows that.
            let size = declared == nil ? fit(image.size) : box
            Image(nsImage: image)
                .resizable()
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel(picture.alt)
                .contentShape(Rectangle())
                .onTapGesture { Lightbox.shared.open(picture, of: album) }
                .onHover { hand.moved(inside: $0) }
        case .failed:
            Text("🖼 \(picture.alt)")
                .font(.system(size: 13.5))
                .foregroundStyle(theme.dim)
        case .loading:
            RoundedRectangle(cornerRadius: 6)
                .fill(theme.dim.opacity(0.12))
                .frame(width: box.width, height: box.height)
        }
    }

    /// What the message says the picture measures. Most Teams images carry it;
    /// one pasted from some clients carries nothing at all.
    private var declared: CGSize? {
        guard let width = picture.width, let height = picture.height, width > 0, height > 0 else {
            return nil
        }
        return CGSize(width: width, height: height)
    }

    /// The space held before the bytes arrive.
    private var box: CGSize { declared.map(fit) ?? Self.strip }

    /// Held for a picture whose size nobody declared. Small enough that being
    /// wrong about it is a nudge rather than a jump.
    private static let strip = CGSize(width: 320, height: 180)

    /// The same picture, no wider than a message should be.
    private func fit(_ size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return Self.strip }
        let shown = min(size.width, Self.limit)
        return CGSize(width: shown, height: shown * size.height / size.width)
    }
}

/// The hand over a picture you can click.
///
/// Selectable text sets an I-beam from the same mouse event, so the hand is
/// asked again once the event is done, the way a link's is. Only the hand:
/// re-asking the arrow on the way out would beat the link the pointer has just
/// reached, which asks for its own hand from that same event.
@MainActor
final class Hand {
    private var inside = false

    func moved(inside: Bool) {
        self.inside = inside
        guard inside else {
            NSCursor.arrow.set()
            return
        }
        NSCursor.pointingHand.set()
        Task { @MainActor in
            guard self.inside else { return }
            NSCursor.pointingHand.set()
        }
    }
}
