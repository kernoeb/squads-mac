import AppKit
import Combine
import Foundation

/// One banner's worth of a message.
struct Nudge: Identifiable, Equatable, Sendable {
    /// The message id, so the same message arriving twice shows once.
    let id: String
    /// Nil for a meeting reminder, which opens the calendar instead.
    let chat: Chat.ID?
    /// Who sent it, and the chat's own name when it is a group.
    let who: String
    let group: String?
    /// The MRI, which is what fetches the face and picks its tint.
    let key: String
    let body: String
    /// How long it stays. A meeting reminder missed in five seconds is a
    /// meeting missed.
    var life: Duration = Notifier.life
}

/// What is worth interrupting someone over, and the dock badge.
///
/// The push stream carries far more than a person wants to see: your own
/// messages come back on it, a reconnect replays what you have already read,
/// and the chat you are looking at needs no banner at all. Everything that
/// decides is a pure function here, because the rule is the whole feature.
@MainActor
final class Notifier: ObservableObject {
    static let shared = Notifier()

    /// The banners on screen, newest last. Never more than `most`.
    @Published private(set) var showing: [Nudge] = []

    /// Nothing is shown and nothing sounds. Survives a relaunch: a mute you
    /// have to set again every morning is not a mute.
    @Published var muted: Bool { didSet { store(muted, at: Key.muted) } }

    /// Names only, no words. For sharing a screen where the banner can be seen.
    @Published var hidesText: Bool { didSet { store(hidesText, at: Key.hidesText) } }

    /// Whether a group has to name you to interrupt you. Teams itself banners
    /// every group chat, which is a lot of Support IT; turn this off to match it.
    @Published var quietGroups: Bool { didSet { store(quietGroups, at: Key.quietGroups) } }

    /// Which display the banner appears on, by the name macOS gives it. Nil is
    /// the one holding the menu bar.
    @Published var screen: String? { didSet { store(screen, at: Key.screen) } }

    /// The displays there are, refreshed when one is plugged in or unplugged.
    @Published private(set) var screens: [String] = []

    /// Opens the chat a banner was clicked on. Set by the session, which is
    /// what routes the stream in here in the first place.
    var onOpen: ((Chat.ID) -> Void)?

    /// Opens the calendar, for a meeting reminder.
    var onOpenCalendar: (() -> Void)?

    /// The panel the banners are drawn in, made the first time one is needed.
    ///
    /// Owned here rather than by the app delegate: SwiftUI installs its own
    /// delegate and forwards to ours, and `applicationDidFinishLaunching` has
    /// already been posted by the time it does.
    private lazy var panel = BannerWindow(notifier: self)

    /// How long a banner stays, and how many stack up.
    nonisolated static let life: Duration = .seconds(5)
    static let most = 3

    /// A small sound rather than the system alert. Pick another from
    /// `/System/Library/Sounds`.
    static let sound = "Tink"

    private enum Key {
        static let muted = "notifications.muted"
        static let hidesText = "notifications.hidesText"
        static let quietGroups = "notifications.quietGroups"
        static let screen = "notifications.screen"
    }

    private init() {
        let defaults = UserDefaults.standard
        muted = defaults.bool(forKey: Key.muted)
        hidesText = defaults.bool(forKey: Key.hidesText)
        // On unless it has been turned off, so a first run is quiet rather
        // than loud. `bool(forKey:)` cannot tell "never set" from "false".
        quietGroups = defaults.object(forKey: Key.quietGroups) as? Bool ?? true
        screen = defaults.string(forKey: Key.screen)
        screens = NSScreen.screens.map(\.localizedName)
        watchScreens()
    }

    private func store(_ value: Any?, at key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }

    private var sink: AnyCancellable?

    private func watchScreens() {
        sink = NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                self?.screens = NSScreen.screens.map(\.localizedName)
            }
    }

    // MARK: - The rule

    /// Nothing that arrived before this moment is worth a banner. Set once the
    /// launch has finished, because the socket announces its whole backlog as
    /// soon as it connects. A later reconnect replays the same way, and this
    /// line is years old by then: `bannered` is what answers that one.
    private var since = Date.distantFuture

    func arm() { since = Date() }

    /// Back to letting nothing through, for a sign-out: the next launch fetch
    /// will put on screen whatever the socket is about to replay.
    func disarm() { since = .distantFuture }

    /// Called for every event on the stream. Only a new message can get past.
    func apply(_ event: StreamEvent, me: String?, myName: String, open: Chat.ID?, chats: [Chat]) {
        guard case .message(let post) = event else { return }
        guard Self.worth(post, me: me, open: open, active: NSApp.isActive, muted: muted, since: since)
        else { return }
        guard Self.concerns(
            post, chat: chats.first { $0.id == post.chat }, named: myName, quietly: quietGroups
        ) else { return }
        guard let nudge = Self.nudge(from: post, in: chats, hidingText: hidesText) else { return }
        show(nudge)
    }

    /// Whether a message is for you rather than merely near you.
    ///
    /// A direct chat is always for you. A group is when it names you, which is
    /// the only way to tell a question from the afternoon's chatter. A chat the
    /// list has never heard of counts as direct: better one banner too many
    /// than losing the first message of a conversation nobody has opened yet.
    /// A team channel is never in the list, and Teams only rings for a post
    /// there that names you, so this does the same whatever the setting.
    nonisolated static func concerns(
        _ post: StreamEvent.Post, chat: Chat?, named who: String, quietly: Bool
    ) -> Bool {
        if chat == nil, post.chat.hasSuffix("@thread.tacv2") {
            return names(who, in: post.html, or: post.text)
        }
        guard quietly else { return true }
        guard let chat, !chat.isDirect || chat.isMeeting else { return true }
        // A name `users me` never gave would otherwise silence every group for
        // the whole session, which is the one failure nobody would notice.
        guard !who.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        return names(who, in: post.html, or: post.text)
    }

    /// Whether the message names you.
    ///
    /// Teams wraps a mention in a span of its own, and what is inside is what
    /// the sender saw: your whole name, or half of it, because a name picked
    /// from the list in two goes arrives as two mentions. The plain text is
    /// the fallback for a CLI too old to carry the HTML.
    nonisolated static func names(_ who: String, in html: String, or text: String) -> Bool {
        // The whole name and each half of it: Teams writes whichever the
        // sender picked from the list.
        var parts = Set(
            who.split(whereSeparator: \.isWhitespace).map { Self.folded(String($0)) }
                .filter { !$0.isEmpty }
        )
        guard !parts.isEmpty else { return false }
        parts.insert(Self.folded(who))

        // A quote carries the mentions of the message it answers, and those
        // named someone at the time rather than now.
        let own = Self.unquoted(html)
        for mention in Self.mentions(in: own) where parts.contains(Self.folded(mention)) {
            return true
        }
        let plain = Self.folded(text)
        return parts.contains { plain.contains("@\($0)") }
    }

    /// The text of every mention in the HTML, in the order they appear.
    private nonisolated static func mentions(in html: String) -> [String] {
        Self.mention.matches(in: html, range: NSRange(html.startIndex..., in: html))
            .compactMap { match in
                Range(match.range(at: 1), in: html).map { String(html[$0]) }
            }
    }

    /// What is left once every quoted message is taken out.
    private nonisolated static func unquoted(_ html: String) -> String {
        Self.quote.stringByReplacingMatches(
            in: html, range: NSRange(html.startIndex..., in: html), withTemplate: " "
        )
    }

    /// Case and accents dropped: a mention is typed by Teams, not by hand, but
    /// a name in plain text is whatever the sender managed.
    private nonisolated static func folded(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private nonisolated static let mention = try! NSRegularExpression(
        pattern: #"itemtype="http://schema\.skype\.com/Mention"[^>]*>([^<]*)<"#
    )
    private nonisolated static let quote = try! NSRegularExpression(
        pattern: "<blockquote[^>]*>.*?</blockquote>", options: [.dotMatchesLineSeparators]
    )

    /// Whether this message earns a banner.
    ///
    /// `active` is whether the app is in front: a message landing in the chat
    /// you are reading needs nothing, but the same chat behind another app does.
    nonisolated static func worth(
        _ post: StreamEvent.Post,
        me: String?,
        open: Chat.ID?,
        active: Bool,
        muted: Bool,
        since: Date
    ) -> Bool {
        guard !muted else { return false }
        guard post.fromMRI != me else { return false }
        // The message's own compose time, not when the CLI printed it, so a
        // replayed backlog is old however fresh the line is.
        guard post.at > since else { return false }
        return !(active && post.chat == open)
    }

    /// What the banner says, or nil for something not worth saying.
    nonisolated static func nudge(
        from post: StreamEvent.Post, in chats: [Chat], hidingText: Bool
    ) -> Nudge? {
        let chat = chats.first { $0.id == post.chat }
        let words = summary(of: Conversation.blocks(of: post))
        // No words at all is a picture, a file, or one of Teams' own notices
        // about the chat. The first two are worth saying and carry an author;
        // the notices carry none.
        guard !words.isEmpty || !post.from.isEmpty else { return nil }

        return Nudge(
            id: post.id,
            chat: post.chat,
            who: post.from.isEmpty ? chat?.title ?? "Someone" : post.from,
            // Only a group needs naming: in a direct chat the sender is the chat.
            group: chat?.isDirect == false ? chat?.title : nil,
            key: post.fromMRI,
            body: hidingText ? "New message" : (words.isEmpty ? "Sent an attachment" : words)
        )
    }

    /// One line of what a message says, quotes left out.
    ///
    /// A reply opens with the message it answers, and a banner carrying that
    /// reads as the old message rather than the new one.
    nonisolated static func summary(of blocks: [HTMLBlock]) -> String {
        let words = blocks.compactMap { block -> String? in
            switch block.kind {
            case .paragraph(let runs), .bullet(let runs), .numbered(_, let runs):
                return runs.map(\.body).joined()
            case .code(let source): return source
            case .card(let inner): return summary(of: inner)
            case .table(let rows):
                return rows.joined().map { summary(of: $0.blocks) }.joined(separator: " ")
            case .image, .gap: return nil
            case .quote: return nil
            }
        }
        let line = words.joined(separator: " ").split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard line.isEmpty else { return line }
        let pictures = blocks.contains { block in
            if case .image = block.kind { return true }
            return false
        }
        return pictures ? "Sent a picture" : ""
    }

    /// The dock badge: how many chats have something unread. Nil rather than
    /// "0", which draws an empty red disc.
    nonisolated static func badge(for chats: [Chat]) -> String? {
        let count = chats.filter(\.unread).count
        return count == 0 ? nil : String(count)
    }

    /// The banner before a meeting. Muting silences it like any other.
    func remind(_ meeting: Meeting) {
        guard !muted, let nudge = Self.reminder(for: meeting, hidingText: hidesText) else { return }
        show(nudge)
    }

    nonisolated static func reminder(for meeting: Meeting, hidingText: Bool) -> Nudge? {
        guard meeting.attended else { return nil }
        let time = Agenda.format(meeting.start, "HH:mm")
        let subject = meeting.subject.isEmpty ? "Meeting" : meeting.subject
        return Nudge(
            id: "meeting:\(Agenda.reminderKey(meeting))",
            chat: nil,
            who: hidingText ? "Meeting" : subject,
            group: nil,
            key: "",
            body: hidingText ? "Starts at \(time)" : [
                "Starts at \(time)", meeting.place,
            ].compactMap { $0 }.joined(separator: " · "),
            life: .seconds(60)
        )
    }

    // MARK: - The stack

    /// Every message bannered this session: the ids as a set, and the same ids
    /// in order so the oldest can be forgotten. A reconnect hands the recent
    /// past over again, and those are newer than `since` however long ago you
    /// read them, so the id is the only thing that tells them apart.
    private var bannered: Set<Nudge.ID> = []
    private var history: [Nudge.ID] = []
    private static let remembered = 500

    /// Adds a banner, dropping the oldest when the stack is full.
    func show(_ nudge: Nudge) {
        guard bannered.insert(nudge.id).inserted else { return }
        history.append(nudge.id)
        if history.count > Self.remembered { bannered.remove(history.removeFirst()) }
        // Before the stack changes, so the panel is watching in time to see it.
        _ = panel
        showing = Self.kept(showing + [nudge], limit: Self.most)
        ring()
        wait(for: nudge.id)
    }

    /// The newest `limit`, in the order they arrived. A message goes before a
    /// meeting reminder, or three messages in its minute would hide the meeting.
    nonisolated static func kept(_ nudges: [Nudge], limit: Int) -> [Nudge] {
        var kept = nudges
        while kept.count > limit {
            kept.remove(at: kept.firstIndex { $0.chat != nil } ?? 0)
        }
        return kept
    }

    func dismiss(_ id: Nudge.ID) {
        timers.removeValue(forKey: id)?.cancel()
        showing.removeAll { $0.id == id }
    }

    /// The click: the chat opens and the window comes forward.
    func open(_ nudge: Nudge) {
        dismiss(nudge.id)
        NSApp.activate()
        NSApp.windows.first { $0.canBecomeKey }?.makeKeyAndOrderFront(nil)
        if let chat = nudge.chat { onOpen?(chat) } else { onOpenCalendar?() }
    }

    /// The pointer is over the stack, so nothing goes away under it. Leaving
    /// starts every banner's clock again rather than resuming it: you have just
    /// read them, and a banner vanishing the instant you look away is worse
    /// than one that stays a moment too long.
    func hold(_ holding: Bool) {
        held = holding
        for timer in timers.values { timer.cancel() }
        timers = [:]
        guard !holding else { return }
        for nudge in showing { wait(for: nudge.id) }
    }

    private var held = false
    private var timers: [Nudge.ID: Task<Void, Never>] = [:]

    private func wait(for id: Nudge.ID) {
        // One landing under the pointer waits with the rest, rather than going
        // away on its own and moving the stack you are reading.
        guard !held else { return }
        timers[id]?.cancel()
        timers[id] = Task { [weak self] in
            try? await Task.sleep(for: self?.showing.first { $0.id == id }?.life ?? Self.life)
            guard !Task.isCancelled else { return }
            self?.dismiss(id)
        }
    }

    // MARK: - The sound

    /// When the last one played. A burst of five messages is one sound, not
    /// five: the second onwards say nothing the first did not.
    private var rang = Date.distantPast
    private static let quiet: TimeInterval = 1.5

    private func ring() {
        guard Date().timeIntervalSince(rang) > Self.quiet else { return }
        rang = Date()
        NSSound(named: Self.sound)?.play()
    }
}
