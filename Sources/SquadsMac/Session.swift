import AppKit
import Combine
import Foundation

/// The app's root model: what the CLI says about the account, and the wiring
/// from the event stream into the chat list and the open conversation.
@MainActor
final class Session: ObservableObject {
    enum State: Equatable {
        /// No usable binary, or the CLI refused to run.
        case broken(String)
        case signedOut
        case ready
    }

    /// The window is drawn at once and filled in as answers arrive, so this
    /// only changes for the two cases where there is nothing to draw.
    @Published private(set) var state: State = .ready
    @Published private(set) var name = ""

    /// What the right-hand side shows: the chat picked in the list, the
    /// calendar, or an email.
    enum Pane: Equatable { case chat, calendar, mail }
    @Published private(set) var pane: Pane = .chat {
        // Mail has no push, so it is only read again while it is on screen.
        didSet { mailbox.onScreen = pane == .mail }
    }

    /// Which list the sidebar shows.
    enum Tab: Equatable { case chats, channels }
    @Published private(set) var tab: Tab = .chats

    let stream = Stream()
    let chats = Chats()
    let channels = Channels()
    let conversation = Conversation()
    let signIn = SignIn()
    let agenda = Agenda()
    let mailbox = Mailbox()
    /// The chat or channel the calendar or the mail covered, for the way back.
    private var away: String?

    private var sink: AnyCancellable?
    /// Keeps the dock badge equal to the number of unread chats.
    private var badge: AnyCancellable?
    private var started = false
    private var resyncing = false
    /// Whether the chat list this launch fetched has landed. Until it has,
    /// there is nothing on screen a resync could correct.
    private var loaded = false

    func begin() async {
        guard !started else { return }
        started = true

        guard CLI.locate() != nil else {
            state = .broken(CLI.Failure.notFound.localizedDescription)
            return
        }

        let launch = ContinuousClock.now
        // Three things that do not depend on each other: who you are, the chat
        // list, and the push socket. Run them together rather than in a queue.
        listen()
        stream.start()
        async let who: Void = Timing.step("users me") { await self.identify() }
        async let list: Void = Timing.step("chats list") { await self.chats.load() }
        // What a reaction key draws as, and which custom emotes earlier
        // sessions saw. Both are wanted before the first conversation paints.
        async let emoji: Void = Timing.step("emoji list") { await Emoji.shared.load() }
        Emotes.shared.recall()
        // After the two fetches are away, so reading a file never delays them.
        // The window has its real rows from here; the fetch corrects them.
        await Timing.step("chats restored") { await self.chats.restore() }
        Timing.note("list on screen", took: launch.duration(to: .now))
        // From the cached list when there is one, so it does not wait for the fetch.
        let asked = askPresence()
        _ = await (who, list, emoji)
        Timing.note("chats on screen", took: launch.duration(to: .now))
        if !asked { askPresence() }

        // Every command fails the same way without a token, so the chat list
        // answers the sign-in question too. No separate `auth status` round trip.
        if signedOut() { return }

        loaded = true
        // Only from here is a message on the stream news. Everything before it
        // is the socket handing over the backlog the launch fetch already has.
        Notifier.shared.arm()

        // Nothing the window runs reports activity, so until this the company
        // sees you offline while this is the only client you have open.
        MyPresence.claim()
        MyPresence.followSleep()
        agenda.watch()
        mailbox.watch()

        // Read ahead, so the Channels tab is ready before anyone opens it.
        Task {
            await channels.restore()
            if !channels.loaded, !channels.loading { await channels.load() }
        }

        // Now the list is on screen and `me` is known, read the top of it in
        // the background so the first chat opened is already there.
        conversation.prefetch(chats.all.map(\.id))
    }

    /// Whether the last chat fetch failed for want of a token, and switching
    /// the window to the sign-in screen if it did. A token dies mid-session as
    /// readily as between two launches, so every fetch is asked, not only the
    /// first.
    @discardableResult
    private func signedOut() -> Bool {
        guard let failure = chats.error, CLI.saysSignedOut(failure) else { return false }
        state = .signedOut
        signIn.refused(failure)
        stream.stop()
        agenda.stopWatching()
        mailbox.stopWatching()
        // The rows behind the sign-in screen belong to the account that just
        // went away, and so does the count the dock is showing for them.
        Notifier.shared.disarm()
        NSApp.dockTile.badgeLabel = nil
        return true
    }

    /// Fetches the presence of everyone in the list, unless the list is empty.
    @discardableResult
    private func askPresence() -> Bool {
        let ids = chats.all.flatMap { $0.people.map(\.id) }
        guard !ids.isEmpty else { return false }
        Task { await Timing.step("presence") { await Presences.shared.fetch(ids) } }
        return true
    }

    /// Picks the session back up once a token has been stored. Everything on
    /// screen was fetched by the account that just went away.
    func resume() async {
        state = .ready
        started = false
        loaded = false
        chats.forget()
        channels.forget()
        Presences.shared.forget()
        agenda.forget()
        mailbox.forget()
        away = nil
        if pane == .calendar { Task { await agenda.load() } }
        await begin()
        if state == .ready { signIn.settled() }
        if tab == .channels { await channels.load() }
    }

    /// Kills the watch child and gives your availability back to Teams. Called
    /// on the way out, where nothing else will.
    func stop() {
        stream.stop()
        MyPresence.release()
    }

    /// Your own MRI, so the list and the conversation can tell your messages
    /// from everyone else's. `users me` gives the bare id; Teams addresses you
    /// as `8:orgid:<id>` everywhere else.
    private func identify() async {
        struct Me: Decodable, Sendable {
            let id: String
            let displayName: String?
        }
        guard let me = try? await CLI.json(Me.self, ["users", "me"]) else { return }

        name = me.displayName ?? ""
        chats.me = "8:orgid:\(me.id)"
        conversation.me = chats.me
        conversation.myName = name
    }

    private func listen() {
        conversation.onSend = { [weak self] id in self?.chats.lift(id) }
        Notifier.shared.onOpen = { [weak self] id in
            Task { await self?.select(id) }
        }
        Notifier.shared.onOpenCalendar = { [weak self] in
            Task { await self?.showCalendar() }
        }
        mailbox.onSignedOut = { [weak self] in
            Task { await self?.resync() }
        }

        badge = chats.$all
            .map(Notifier.badge)
            .removeDuplicates()
            .sink { NSApp.dockTile.badgeLabel = $0 }

        sink = stream.events.sink { [weak self] event in
            guard let self else { return }
            chats.apply(event)
            channels.apply(event, me: chats.me)
            conversation.apply(event)
            Presences.shared.apply(event)
            // After the chat list, which is where the banner reads the chat's
            // own name from, and which has just moved this chat to the top.
            Notifier.shared.apply(
                event, me: chats.me, myName: name, open: channels.open ?? chats.open,
                chats: chats.all
            )
            // The socket dropped events, so what is on screen may have holes.
            // Except at startup: the socket reports its backlog as soon as it
            // connects, and the list this launch is already fetching covers it.
            // Answering that with a second fetch left the window saying
            // "resync" for as long as one takes, over nothing.
            if case .loss = event {
                if loaded {
                    Task { await self.resync() }
                } else {
                    stream.clearLoss()
                }
            }
        }
    }

    func select(_ id: Chat.ID) async {
        // A banner for a post that names you hands over a channel id.
        if Channel.isChannel(id) {
            await showChannel(id)
            return
        }
        pane = .chat
        // A banner can open a chat while the channels are listed.
        tab = .chats
        channels.open = nil
        chats.open = id
        chats.markRead(id)
        // Whether a read marker in this chat can only be the one other
        // person's. Set before the chat opens, because opening fetches it.
        let chat = chats.all.first { $0.id == id }
        conversation.direct = chat?.isDirect == true
        conversation.people = chat?.people ?? []
        // The highlight is one line of the list; opening the chat lays out
        // sixty messages. Both in one pass held the highlight back until the
        // messages were ready, so the second one waits for the first to draw.
        await nextFrame()
        await conversation.open(id)
    }

    func showTab(_ next: Tab) async {
        tab = next
        if next == .channels, !channels.loaded, !channels.loading { await channels.load() }
    }

    /// Opens a team channel, read only. Nothing in the chat list is open
    /// meanwhile, so a message there can still earn a banner.
    func showChannel(_ id: Channel.ID) async {
        pane = .chat
        // Not awaited: a banner should not wait on the channel list. The load
        // marks this channel read once it lands.
        tab = .channels
        if !channels.loaded, !channels.loading { Task { await channels.load() } }
        chats.open = nil
        channels.open = id
        channels.markRead(id)
        conversation.direct = false
        conversation.people = []
        await nextFrame()
        await conversation.open(id)
    }

    /// Nothing is open in the list while the calendar shows, so a message
    /// landing in the chat behind it stays unread and can earn a banner.
    /// Back to the chat or channel the calendar or the mail covered.
    func showTeams() async {
        guard pane != .chat else { return }
        if let id = away {
            await select(id)
        } else {
            pane = .chat
        }
    }

    func showCalendar() async {
        if pane == .chat { away = channels.open ?? chats.open }
        pane = .calendar
        chats.open = nil
        channels.open = nil
        await agenda.load()
    }

    /// Like the calendar: nothing in the chat list is open behind it.
    func showMail() {
        if pane == .chat { away = channels.open ?? chats.open }
        pane = .mail
        chats.open = nil
        channels.open = nil
    }

    /// Opens the mail and the newest message already read, so the reader can
    /// be captured without the pointer and without marking anything read.
    /// A value other than 1 picks the first one whose subject contains it.
    func mailDrill(_ subject: String) async {
        showMail()
        for _ in 0..<60 where !mailbox.loaded { try? await Task.sleep(for: .milliseconds(250)) }
        let wanted = mailbox.messages.first {
            !$0.unread && (subject == "1" || $0.subject.localizedCaseInsensitiveContains(subject))
        }
        if let wanted { mailbox.show(wanted.id) }
    }

    /// Resumes once the run loop has drawn the frame carrying whatever the
    /// caller changed. Order 3,000,000 is past Core Animation's own commit.
    private func nextFrame() async {
        await withCheckedContinuation { continuation in
            let observer = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 3_000_000
            ) { observer, _ in
                CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
                continuation.resume()
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }

    /// One resync at a time. The push socket reports its backlog as a burst of
    /// `message_loss` lines, and each one alone would spawn another pair of CLI
    /// processes over the same two loads.
    func resync() async {
        guard !resyncing else { return }
        resyncing = true
        defer { resyncing = false }
        await chats.load()
        if signedOut() { return }
        if channels.loaded || tab == .channels { await channels.load() }
        await conversation.reload()
        if pane == .calendar { await agenda.load(force: true) }
        if pane == .mail { await mailbox.load() }
        stream.clearLoss()
    }
}
