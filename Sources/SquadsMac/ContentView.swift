import AppKit
import SwiftUI

struct ContentView: View {
    /// Owned by the app delegate, which also needs it to stop the watch child
    /// on the way out.
    @ObservedObject var session: Session
    @ObservedObject private var lightbox = Lightbox.shared
    @Environment(\.colorScheme) private var scheme

    private var theme: Theme { .of(scheme) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(theme.rule)
            body(for: session.state)
        }
        .background {
            Glass()
                .overlay(theme.background.opacity(theme.glassWash))
                .ignoresSafeArea()
        }
        .background(TransparentWindow())
        // The window buttons float over the content, so the header has to start
        // at the very top to sit level with them.
        .ignoresSafeArea(.container, edges: .top)
        // Over everything, including the chat list. Only opening and closing it
        // reaches this far: where the viewer is and how far in it is zoomed are
        // its own state, so a drag there never lays the message list out.
        .overlay {
            // The fade is scoped to the overlay. On the whole window it would
            // animate whatever else lands in the same tick, list included.
            ZStack {
                if let album = lightbox.showing {
                    LightboxView(album: album)
                        .id(album.key)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: lightbox.showing == nil)
        }
        .task {
            await session.begin()
            if let chat = ResizeDrill.chat { await session.select(chat) }
            if let chat = ProcessInfo.processInfo.environment["SQUADS_MAC_CHAT"] { await session.select(chat) }
            if let subject = ProcessInfo.processInfo.environment["SQUADS_MAC_MAIL"] {
                await session.mailDrill(subject)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .reloadChats)) { _ in
            Task { await session.resync() }
        }
    }

    @ViewBuilder
    private func body(for state: Session.State) -> some View {
        switch state {
        case .broken(let why):
            Notice(
                title: "squads-cli will not run",
                detail: why,
                command: nil,
                theme: theme
            )
        case .signedOut:
            SignInView(model: session.signIn, theme: theme) {
                Task { await session.resume() }
            }
        case .ready:
            HStack(spacing: 0) {
                sidebar
                Divider().overlay(theme.rule)
                conversation
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Squads")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.text)
            StreamLight(stream: session.stream, theme: theme) {
                Task { await session.resync() }
            }

            Spacer()

            Button(action: { Task { await session.resync() } }) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.dim)
            .help("Reload (⌘R)")
        }
        .padding(.leading, (lights ?? Self.lightsFallback) + Self.lightsGap)
        .padding(.trailing, 22)
        // Equal above and below, which makes the strip title-bar height and
        // puts the title's centre on the window buttons' centre.
        .padding(.vertical, 5)
        // The title bar is hidden, so this strip is what you drag the window by.
        // It also measures the buttons the title has to clear.
        .background(WindowDragArea { lights = $0 })
    }

    /// Where the close/minimise/zoom buttons end. macOS places them, so the
    /// title is measured off the real ones rather than off a written-down number.
    @State private var lights: CGFloat?

    /// Used until the window exists, or if it ever has no buttons. Leaves the
    /// same inset the header carried before it was measured.
    private static let lightsFallback: CGFloat = 64
    private static let lightsGap: CGFloat = 10

    private var sidebar: some View {
        VStack(spacing: 0) {
            TeamsRow(chats: session.chats, selected: session.pane == .chat, theme: theme)
                .contentShape(Rectangle())
                .onTapGesture { Task { await session.showTeams() } }
                .padding(.top, 10)
            PaneRow(symbol: "calendar", title: "Calendar", selected: session.pane == .calendar, theme: theme)
                .contentShape(Rectangle())
                .onTapGesture { Task { await session.showCalendar() } }
            MailRow(mailbox: session.mailbox, selected: session.pane == .mail, theme: theme)
                .contentShape(Rectangle())
                .onTapGesture { session.showMail() }
            Divider().overlay(theme.rule).padding(.top, 8)
            // The calendar has no list of its own, so the Teams one stays under it.
            switch session.pane == .mail ? nil : session.tab {
            case nil:
                MailList(mailbox: session.mailbox, theme: theme)
            case .chats?:
                SidebarTabs(tab: session.tab, theme: theme) { tab in
                    Task { await session.showTab(tab) }
                }
                Sidebar(chats: session.chats, theme: theme) { id in
                    Timing.click()
                    Task { await session.select(id) }
                }
            case .channels?:
                SidebarTabs(tab: session.tab, theme: theme) { tab in
                    Task { await session.showTab(tab) }
                }
                ChannelSidebar(channels: session.channels, theme: theme) { id in
                    Task { await session.showChannel(id) }
                }
            }
        }
        .frame(width: 268)
        .background(theme.panel.opacity(0.5))
    }

    @ViewBuilder
    private var conversation: some View {
        switch session.pane {
        case .chat: ConversationView(model: session.conversation, theme: theme)
        case .calendar: CalendarView(agenda: session.agenda, theme: theme)
        case .mail: MailReader(mailbox: session.mailbox, theme: theme)
        }
    }
}

/// The rows above the lists, each its own view so only its badge redraws when
/// its source changes.
private struct TeamsRow: View {
    @ObservedObject var chats: Chats
    let selected: Bool
    let theme: Theme

    var body: some View {
        PaneRow(
            symbol: "bubble.left.and.bubble.right", title: "Teams", selected: selected, theme: theme,
            badge: Notifier.badge(for: chats.all)
        )
    }
}

private struct MailRow: View {
    @ObservedObject var mailbox: Mailbox
    let selected: Bool
    let theme: Theme

    var body: some View {
        PaneRow(
            symbol: "envelope", title: "Mail", selected: selected, theme: theme,
            badge: Mailbox.badge(mailbox.unread)
        )
    }
}

/// The chat list. Its own view so it redraws when the list changes: a nested
/// `ObservableObject` does not reach the view holding the one that owns it.
private struct Sidebar: View {
    @ObservedObject var chats: Chats
    let theme: Theme
    let select: (Chat.ID) -> Void

    var body: some View {
        // Marks the rebuild the stopwatch times to: the highlight is on screen
        // one frame later.
        let _ = Timing.drawn()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if let error = chats.error {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: 0xE05561))
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                if chats.all.isEmpty, chats.loading {
                    ForEach(0..<8, id: \.self) { _ in Placeholder(theme: theme) }
                }
                ForEach(chats.all) { chat in
                    ChatRow(chat: chat, selected: chat.id == chats.open, theme: theme)
                        .contentShape(Rectangle())
                        .onTapGesture { select(chat.id) }
                }
            }
            .padding(.vertical, 10)
        }
        .scrollContentBackground(.hidden)
    }
}

/// Chats or channels, above the list.
private struct SidebarTabs: View {
    let tab: Session.Tab
    let theme: Theme
    let pick: (Session.Tab) -> Void

    var body: some View {
        HStack(spacing: 2) {
            button("Chats", .chats)
            button("Channels", .channels)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(theme.panel.opacity(0.7)))
        .padding(.horizontal, Row.side - 6)
        .padding(.top, 10)
    }

    private func button(_ title: String, _ value: Session.Tab) -> some View {
        Button { pick(value) } label: {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tab == value ? theme.text : theme.dim)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background {
                    if tab == value {
                        RoundedRectangle(cornerRadius: 5).fill(theme.accent.opacity(0.16))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The channels of every team, under its team's name. Favourites only, the
/// way Teams lists them, until the team is unfolded.
private struct ChannelSidebar: View {
    @ObservedObject var channels: Channels
    let theme: Theme
    let select: (Channel.ID) -> Void

    @State private var unfolded: Set<String> = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if let error = channels.error {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: 0xE05561))
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                if channels.all.isEmpty, channels.loading {
                    ForEach(0..<8, id: \.self) { _ in Placeholder(theme: theme) }
                }
                ForEach(channels.teams, id: \.channels.first?.teamID) { team in
                    Text(team.team)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.dim)
                        .lineLimit(1)
                        .padding(.horizontal, Row.side)
                        .padding(.top, 12)
                        .padding(.bottom, 2)
                    let id = team.channels.first?.teamID ?? ""
                    let all = unfolded.contains(id)
                    let shown = Channels.shown(team.channels, all: all, open: channels.open)
                    ForEach(shown) { channel in
                        ChannelRow(channel: channel, selected: channel.id == channels.open, theme: theme)
                            .contentShape(Rectangle())
                            .onTapGesture { select(channel.id) }
                    }
                    if all || shown.count < team.channels.count {
                        Button(all ? "Show fewer channels" : "Show all channels") {
                            if all { unfolded.remove(id) } else { unfolded.insert(id) }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.accent)
                        .padding(.leading, Row.side + 22)
                        .padding(.vertical, 4)
                    }
                }
            }
            .padding(.bottom, 10)
        }
        .scrollContentBackground(.hidden)
    }
}

private struct ChannelRow: View {
    let channel: Channel
    let selected: Bool
    let theme: Theme

    var body: some View {
        HStack(spacing: 8) {
            Text("#")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.dim)
                .frame(width: 14)
            Text(channel.name)
                .font(.system(size: 13, weight: channel.unread ? .semibold : .regular))
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if channel.unread {
                Circle()
                    .fill(theme.accent)
                    .frame(width: 6, height: 6)
            }
        }
        .padding(.horizontal, Row.side)
        .padding(.vertical, 5)
        .background(selected ? theme.accent.opacity(0.16) : .clear)
    }
}

/// One chat in the list.
private struct ChatRow: View {
    let chat: Chat
    let selected: Bool
    let theme: Theme

    var body: some View {
        HStack(spacing: 9) {
            ChatAvatar(chat: chat, theme: theme)

            VStack(alignment: .leading, spacing: 2) {
                Text(chat.title)
                    .font(.system(size: 13, weight: chat.unread ? .semibold : .regular))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(theme.dim)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)

            // On the right, where it cannot push the title around, and taking no
            // room at all when there is nothing to show: otherwise every title
            // truncates early to reserve space for an invisible dot.
            if chat.unread {
                Circle()
                    .fill(theme.accent)
                    .frame(width: 6, height: 6)
            }
        }
        .padding(.leading, Row.side)
        .padding(.trailing, Row.side)
        .padding(.vertical, 7)
        .background(selected ? theme.accent.opacity(0.16) : .clear)
    }

    private var subtitle: String {
        guard !chat.isNotes else { return "just you" }
        let people = chat.isDirect ? "direct" : "\(chat.members) people"
        return chat.isMeeting ? "meeting · \(people)" : people
    }
}

/// The shape of one message row. Shared so the rows and the composer below
/// them start on the same column.
enum Row {
    static let side: CGFloat = 18
    static let gutter: CGFloat = 28
    static let gap: CGFloat = 10
    /// How far a channel reply sits in from its post: past the post's face.
    static let reply: CGFloat = 38
    /// Long lines are tiring to read. The row itself stays full width, so the
    /// hover wash still reads as a row rather than a card.
    static let column: CGFloat = 760
    /// Centres the face in the hover background of a name and one line:
    /// 2 + 34 + 5 = 41 points against 28. A longer message keeps it at the top.
    static let faceDrop: CGFloat = 4.5
    /// Above and below a message's text, and so the hover background's margin.
    /// Uneven because a line box keeps room above the letters for capitals:
    /// even, the words sat 2 points low in the background.
    static let above: CGFloat = 2
    static let below: CGFloat = 5
    /// One line of message text. Taller, the empty gutter of a grouped
    /// message pushed the next one down.
    static let line: CGFloat = 16

    /// The hover background, inside the row so it never covers its neighbours.
    @ViewBuilder
    static func wash(_ color: Color?, heads: Bool) -> some View {
        if let color {
            RoundedRectangle(cornerRadius: 6)
                .fill(color)
                .padding(.horizontal, 8)
                .padding(.top, heads ? 9 - above : 0)
        }
    }
}

private struct ConversationView: View {
    @ObservedObject var model: Conversation
    let theme: Theme

    /// One for the list, handed to every row.
    @State private var latch = SelectionLatch()

    var body: some View {
        if model.chat == nil {
            Notice(
                title: "Pick a chat",
                detail: "New messages arrive on the push stream while the window is open.",
                command: nil,
                theme: theme
            )
        } else {
            VStack(spacing: 0) {
                MessageList(model: model, theme: theme, latch: latch)
                    // Nothing read yet, so the wait has a shape, at the end
                    // where the messages will land. A cached chat skips it.
                    .overlay(alignment: .bottom) {
                        if model.loading, model.messages.isEmpty, model.pending.isEmpty {
                            MessageSkeleton(theme: theme)
                                .padding(.bottom, 16)
                                .allowsHitTesting(false)
                        }
                    }
                    .onChange(of: model.chat) { _, _ in latch.clear() }
                if !model.threaded {
                    Composer(model: model, theme: theme)
                        .overlay(alignment: .bottom) { typingLine }
                }
            }
            // The box takes its own drops. This is the rest of the pane.
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter { $0.isFileURL && !$0.hasDirectoryPath }
                guard model.takesFiles, !files.isEmpty else { return false }
                model.dropped.send(files)
                return true
            }
            .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
                model.expireTyping()
            }
        }
    }

    /// Drawn in the margin under the composer. As a strip above it, it pushed
    /// the whole chat up each time it came and went.
    @ViewBuilder
    private var typingLine: some View {
        if let typing = model.typing {
            Text("\(typing) is typing…")
                .font(.system(size: 11))
                .foregroundStyle(theme.dim)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Row.side + 12)
                .padding(.bottom, 1)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }
}

/// Every row of the open chat, laid out in full. A chat holds sixty messages
/// and what arrives while it is open, so nothing has to be estimated, and the
/// scroll view around it can hold the end exactly.
private struct MessageColumn: View {
    @ObservedObject var model: Conversation
    let theme: Theme
    let latch: SelectionLatch
    /// Told whenever the column's height changes, so it can be measured again.
    let changed: () -> Void
    /// The height of the pane. A chat shorter than it sits at the bottom,
    /// against the composer, the way every chat does.
    var floor: CGFloat = 0

    var body: some View {
        // Built once for the whole list: inside the loop it would be rebuilt
        // for every message.
        let names = model.names
        let receipted = Conversation.receipted(in: model.messages, readUpTo: model.readUpTo)
        // Paired here, not inside the loop: see `Message.lines`.
        let lines = Message.lines(model.messages)
        VStack(alignment: .leading, spacing: 0) {
            if let error = model.error {
                Text(error)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: 0xE05561))
                    .textSelection(.enabled)
                    .padding(.horizontal, Row.side)
                    .padding(.bottom, 12)
            }
            if model.threaded {
                ForEach(Message.threads(lines), id: \.first?.id) { thread in
                    card(thread, names: names, receipted: receipted)
                }
            } else {
                ForEach(lines) { line in
                    row(line, names: names, receipted: receipted)
                }
            }
            ForEach(model.pending) { entry in
                PendingView(
                    entry: entry,
                    author: model.myName,
                    key: model.me ?? model.myName,
                    heads: model.messages.last?.mine != true,
                    theme: theme,
                    retry: { Task { await model.retry(entry.id) } },
                    discard: { model.discard(entry.id) }
                )
            }
        }
        .padding(.top, 14)
        .padding(.bottom, 16)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in changed() }
        // A row that cannot shrink, a card or a picture, would otherwise have
        // the whole column centred and cut on both sides.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: floor, alignment: .bottom)
    }

    /// A channel post and its replies, in a card of their own.
    private func card(
        _ thread: [Message.Line], names: [String: String], receipted: Message.ID?
    ) -> some View {
        let replies = thread.filter(\.indents).count
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(thread) { line in
                if line.indents, line.id == thread.first(where: \.indents)?.id {
                    HStack(spacing: 8) {
                        Text(replies == 1 ? "1 reply" : "\(replies) replies")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.dim)
                        Rectangle().fill(theme.rule).frame(height: 1)
                    }
                    .padding(.leading, Row.side + Row.reply)
                    .padding(.trailing, Row.side)
                    .padding(.top, 8)
                }
                row(line, names: names, receipted: receipted)
            }
        }
        .padding(.bottom, 6)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(theme.panel.opacity(0.55))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(theme.rule, lineWidth: 1)
                }
        }
        .frame(maxWidth: Row.column + 2 * Row.side, alignment: .leading)
        .padding(.horizontal, Row.side - 6)
        .padding(.bottom, 12)
    }

    /// One message. Lifted out of the column because the type checker gives
    /// up on an expression this size, not because it is a view of its own.
    private func row(
        _ line: Message.Line,
        names: [String: String],
        receipted: Message.ID?
    ) -> some View {
        let message = line.message
        return MessageView(
            message: message,
            heads: line.heads,
            indents: line.indents,
            readOnly: model.threaded,
            chat: model.chat ?? "",
            theme: theme,
            receipted: message.id == receipted,
            downloads: model.downloads,
            emails: model.emails,
            names: names,
            latch: latch,
            reveal: { file in Task { await model.reveal(file) } },
            openEmail: { file in Task { await model.openEmail(file) } },
            react: { key in Task { await model.react(to: message.id, key: key) } },
            reply: { model.reply(to: message.id) },
            edit: { model.edit(message.id) },
            remove: { Task { await model.remove(message.id) } }
        )
        .equatable()
        .id(message.id)
    }
}

/// The message list, in an AppKit scroll view the app owns.
///
/// A SwiftUI scroll view estimates the rows it has not built, and steering it
/// from outside left it blank, a frame late and thrown to the top. Here the
/// column is measured in full, and the end is held in the same pass that
/// changes the height, so no frame is ever drawn off it.
private struct MessageList: NSViewRepresentable {
    @ObservedObject var model: Conversation
    let theme: Theme
    let latch: SelectionLatch

    func makeNSView(context: Context) -> ChatScroll {
        let scroll = ChatScroll()
        let column = MessageColumn(model: model, theme: theme, latch: latch) { [weak scroll] in
            scroll?.measure()
        }
        scroll.host(column)
        scroll.chat = model.chat
        ResizeDrill.start(watching: scroll)
        return scroll
    }

    func updateNSView(_ scroll: ChatScroll, context: Context) {
        let column = MessageColumn(model: model, theme: theme, latch: latch) { [weak scroll] in
            scroll?.measure()
        }
        scroll.update(column)
        // A new chat opens at its end, and so does anything you send.
        if scroll.chat != model.chat {
            scroll.chat = model.chat
            scroll.pinToEnd()
        }
        if model.pending.count > scroll.sent {
            scroll.pinToEnd()
        }
        scroll.sent = model.pending.count
    }
}

/// Holds the reader at the end while the column changes height or the window
/// changes size, and leaves them exactly where they are once they scroll up.
private final class ChatScroll: NSScrollView {
    private var column: NSHostingController<MessageColumn>?
    private var document: NSView? { column?.view }
    var chat: Chat.ID?
    /// How many messages were waiting to send at the last update.
    var sent = 0

    /// Whether the reader is at the end. Only their own scrolling changes it,
    /// and anything the app does to the list keeps it.
    private(set) var pinned = true
    /// Set while the app itself moves or resizes the list, so the bounds
    /// changes that causes are not read as the reader scrolling.
    private var adjusting = false
    private var height: CGFloat = 0
    private var link: CADisplayLink?

    /// A reader this close to the end counts as being at the end.
    static let slack: CGFloat = 24

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        contentView.drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
            object: contentView
        )
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func host(_ rows: MessageColumn) {
        let controller = NSHostingController(rootView: rows)
        // Sized from `measure` alone: SwiftUI's own idea of its size knows
        // nothing of the width it is shown at.
        controller.sizingOptions = []
        controller.view.frame = NSRect(x: 0, y: 0, width: contentView.bounds.width, height: 1)
        documentView = controller.view
        column = controller
        measure()
    }

    func update(_ rows: MessageColumn) {
        var rows = rows
        rows.floor = contentView.bounds.height
        column?.rootView = rows
        measure()
    }

    /// Asks SwiftUI how tall the column is at the width it is shown at, then
    /// sizes the list to it and holds the end, before anything is drawn.
    func measure() {
        guard let column else { return }
        let width = contentView.bounds.width
        guard width > 0 else { return }
        let next = column.sizeThatFits(in: NSSize(width: width, height: .infinity)).height
        guard next.isFinite else { return }
        if abs(next - height) > 0.5 { Timing.mark("measured \(Int(next)) at \(Int(width))") }
        height = next
        resizeDocument()
    }

    /// Takes the reader to the end and keeps them there.
    func pinToEnd() {
        pinned = true
        holdEnd()
    }

    /// AppKit tiles on every scroll as well as on a resize, and a measure
    /// lays out every row, so only a new viewport size earns one.
    override func tile() {
        super.tile()
        let size = contentView.bounds.size
        guard size != tiled else { return }
        tiled = size
        if let column, column.rootView.floor != size.height {
            column.rootView.floor = size.height
        }
        measure()
    }
    private var tiled: NSSize = .zero

    private func resizeDocument() {
        guard let document else { return }
        let size = NSSize(width: contentView.bounds.width, height: max(height, 1))
        adjusting = true
        if document.frame.size != size { document.setFrameSize(size) }
        adjusting = false
        if pinned { holdEnd() }
    }

    private func holdEnd() {
        guard let document else { return }
        let end = max(0, document.frame.height - contentView.bounds.height)
        guard abs(contentView.bounds.origin.y - end) > 0.5 else { return }
        adjusting = true
        contentView.scroll(to: NSPoint(x: 0, y: end))
        reflectScrolledClipView(contentView)
        adjusting = false
        Timing.mark("hold end \(Int(end)), now \(Int(contentView.bounds.origin.y)), flipped \(document.isFlipped)")
    }

    @objc private func scrolled() {
        ListMotion.moved()
        guard !adjusting, let document else { return }
        let gap = document.frame.height - contentView.bounds.maxY
        let was = pinned
        pinned = gap <= Self.slack
        if was != pinned { Timing.mark("pinned \(pinned), gap \(Int(gap))") }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard Timing.on, link == nil, window != nil else { return }
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() { MainActor.assumeIsolated { Timing.frame() } }
}

/// Whether a row may take the hover wash. Rows sliding past the pointer each
/// report a hover, and one state change per frame makes the window ask SwiftUI
/// for its minimum size, which lays the whole conversation out again.
///
/// Not published: reading it must not itself rebuild anything.
@MainActor
enum ListMotion {
    private static var last: ContinuousClock.Instant?

    /// A list that moved this recently counts as still moving.
    static let settle = Duration.milliseconds(120)

    static func moved() { last = .now }

    static var settled: Bool {
        guard let last else { return true }
        return last.duration(to: .now) > settle
    }
}

/// One message, as a row of a continuous list rather than a bubble. The
/// background only appears under the pointer, over the whole row.
private struct MessageView: View, Equatable {
    /// Compared by what it draws, so a change elsewhere in the model redraws the
    /// row it belongs to rather than all sixty. The closures are left out: two
    /// closures are never equal, and they capture nothing the rest misses.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message
            && lhs.heads == rhs.heads
            && lhs.indents == rhs.indents
            && lhs.readOnly == rhs.readOnly
            && lhs.chat == rhs.chat
            && lhs.theme == rhs.theme
            && lhs.names == rhs.names
            && lhs.receipted == rhs.receipted
            && lhs.message.files.allSatisfy {
                lhs.downloads[$0.id] == rhs.downloads[$0.id] && lhs.emails[$0.id] == rhs.emails[$0.id]
            }
    }

    let message: Message
    let heads: Bool
    /// A reply in a channel, set in under the post it answers.
    let indents: Bool
    /// A channel: nothing to reply with, react with or delete.
    let readOnly: Bool
    /// Where an image shared as a file is fetched from.
    let chat: Chat.ID
    let theme: Theme
    /// Whether this is the newest message of yours the other person has read.
    let receipted: Bool
    let downloads: [Attachment.ID: Conversation.Download]
    let emails: [Attachment.ID: Email]
    /// Names for the MRIs on the reactions, so a chip can say who.
    let names: [String: String]
    /// Shared by every row of the list: it decides which of them keep their
    /// text selectable. Left out of `==` because it is the same object for all.
    let latch: SelectionLatch
    let reveal: (Attachment) -> Void
    let openEmail: (Attachment) -> Void
    let react: (String) -> Void
    let reply: () -> Void
    let edit: () -> Void
    let remove: () -> Void

    @State private var hovered = false
    @State private var picking = false
    /// Deleting is outward-facing and cannot be taken back, so it is asked
    /// rather than done. The dialog also keeps the row's buttons up while it
    /// is open, the way the reaction picker does.
    @State private var confirming = false
    /// Latched on hover. Text selected here stays selected when the pointer
    /// moves away, which is where ⌘C is usually pressed from, until a few more
    /// rows have been pointed at and `SelectionLatch` takes it back.
    @State private var selectable = false

    var body: some View {
        // Worked out once for the row. A computed property would be walked
        // again for every block, because the loop reads it once per block.
        let album = HTMLBlock.pictures(in: message.blocks)
            + message.files.compactMap { Picture(file: $0, in: chat) }
        HStack(alignment: heads ? .top : .firstTextBaseline, spacing: Row.gap) {
            gutter
            VStack(alignment: .leading, spacing: 3) {
                if heads { name }
                VStack(alignment: .leading, spacing: BlockMetrics.gap) {
                    ForEach(message.blocks) { block in
                        BlockView(block: block, theme: theme, album: album)
                    }
                    ForEach(message.files) { file in
                        if let email = emails[file.id] {
                            EmailCard(
                                email: email,
                                download: downloads[file.id],
                                theme: theme,
                                open: { openEmail(file) }
                            )
                        } else if let picture = Picture(file: file, in: chat) {
                            FilePicture(
                                picture: picture,
                                file: file,
                                download: downloads[file.id],
                                theme: theme,
                                album: album,
                                reveal: { reveal(file) }
                            )
                        } else {
                            AttachmentView(
                                file: file,
                                download: downloads[file.id],
                                theme: theme,
                                reveal: { reveal(file) }
                            )
                        }
                    }
                    if !message.reactions.isEmpty {
                        ReactionsRow(
                            reactions: message.reactions,
                            names: names,
                            theme: theme,
                            toggle: readOnly ? { _ in } : react
                        )
                    }
                }
            }
            .frame(maxWidth: Row.column, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.leading, indents ? Row.reply : 0)
        .padding(.horizontal, Row.side)
        .padding(.top, heads ? 9 : Row.above)
        .padding(.bottom, Row.below)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { Row.wash(hovered ? theme.hover : nil, heads: heads) }
        // Overlays, so neither moves a message. A row of its own would push
        // the conversation down every time the pointer crossed it.
        .overlay(alignment: .topTrailing) { actions }
        // Level with the end of the message rather than its top, so the eye
        // reads as belonging to what you wrote.
        .overlay(alignment: .bottomTrailing) { eye }
        .contentShape(Rectangle())
        // Every pointer move, not only entering: a hover refused while the list
        // was moving, at launch under a still pointer, is taken on the next one.
        // State changes only when the wash comes or goes. Leaving is always taken.
        .onContinuousHover { phase in
            let inside = if case .active = phase { true } else { false }
            guard inside != hovered, !inside || ListMotion.settled else { return }
            hovered = inside
            guard inside else { return }
            selectable = true
            latch.take(message.id) { selectable = false }
        }
        .modifier(Selectable(on: selectable))
    }

    /// They have read this far. Only on the newest message of yours behind
    /// their marker, which is the one that says how far they got.
    @ViewBuilder
    private var eye: some View {
        if receipted {
            Image(systemName: "eye.fill")
                .font(.system(size: 10))
                .foregroundStyle(theme.dim)
                .padding(.trailing, Row.side)
                // Off the row's bottom edge, so it sits on the last line of
                // the message rather than under it.
                .padding(.bottom, 2)
                .help("Read")
        }
    }

    /// What you can do to a message. Only there under the pointer, or while
    /// the picker it opened is still up.
    @ViewBuilder
    private var actions: some View {
        if (hovered || picking || confirming) && !readOnly {
            HStack(spacing: 4) {
                Button(action: reply) {
                    chip("arrowshape.turn.up.left")
                }
                .buttonStyle(.plain)
                .help("Reply")

                Button { picking = true } label: {
                    chip("face.smiling")
                }
                .buttonStyle(.plain)
                .help("React")
                .popover(isPresented: $picking, arrowEdge: .bottom) {
                    ReactionPicker(theme: theme) { key in
                        picking = false
                        react(key)
                    }
                }
                if message.editable != nil {
                    Button(action: edit) {
                        chip("pencil")
                    }
                    .buttonStyle(.plain)
                    .help("Edit")
                }
                // Only your own. Teams refuses anyone else's, and a button that
                // always answers no is worse than no button.
                if message.mine {
                    Button { confirming = true } label: {
                        chip("trash")
                    }
                    .buttonStyle(.plain)
                    .help("Delete")
                    .confirmationDialog(
                        "Delete this message?",
                        isPresented: $confirming
                    ) {
                        Button("Delete", role: .destructive) { remove() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Everyone in the chat loses it. You cannot undo this.")
                    }
                }
            }
            .padding(.trailing, Row.side)
        }
    }

    /// The look both buttons share: a small square that reads over a message.
    private func chip(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12))
            .foregroundStyle(theme.dim)
            .frame(width: 20, height: 20)
            .background {
                RoundedRectangle(cornerRadius: 6).fill(theme.panel.opacity(0.9))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(theme.rule, lineWidth: 1)
            }
    }

    @ViewBuilder
    private var gutter: some View {
        if heads {
            Avatar(name: message.author, key: message.authorMRI, theme: theme)
                .padding(.top, Row.faceDrop)
        } else {
            // A continuation line carries no name and no avatar. Its time is
            // there only while you point at it, so the gutter stays quiet.
            Text(hovered ? message.at.formatted(date: .omitted, time: .shortened) : "")
                .font(.system(size: 9.5))
                .foregroundStyle(theme.dim)
                .lineLimit(1)
                // On the text's baseline: centred, it sat higher than the words.
                .frame(width: Row.gutter, alignment: .trailing)
        }
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(message.author.isEmpty ? "Unknown" : message.author)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(theme.mark(for: message.authorMRI))
            Text(stamp)
                .font(.system(size: 10))
                .foregroundStyle(theme.dim)
            if message.edited {
                Text("edited")
                    .font(.system(size: 9.5))
                    .foregroundStyle(theme.dim)
            }
        }
    }

    private var stamp: String {
        Calendar.current.isDateInToday(message.at)
            ? message.at.formatted(date: .omitted, time: .shortened)
            : message.at.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Which rows keep their text selectable, newest first.
///
/// Selection is a hosted AppKit view per run of text, and each one asks for a
/// layout of the whole list every time SwiftUI updates it. Latching a row on
/// hover and never letting go left one per row scrolled past — 97 of them in
/// the window that froze — and a pass that never settles: the main thread
/// spins at 100% and the window stops answering. Only the last few rows
/// pointed at keep theirs.
@MainActor
final class SelectionLatch {
    /// Enough to cross a couple of rows on the way to ⌘C.
    static let depth = 3

    private var rows: [(id: Message.ID, drop: () -> Void)] = []

    /// Give this row the latch, and take it from the oldest one over the depth.
    func take(_ id: Message.ID, drop: @escaping () -> Void) {
        guard rows.last?.id != id else { return }
        rows.removeAll { $0.id == id }
        rows.append((id, drop))
        while rows.count > Self.depth {
            rows.removeFirst().drop()
        }
    }

    /// Another chat. Its rows are gone, and so are the closures into them.
    func clear() { rows.removeAll() }

    /// How many rows hold it. For the tests.
    var held: Int { rows.count }
}

/// Selectable text costs a focus responder per line, and SwiftUI walks all of
/// them on every redraw of the list. Sixty rows of that is most of what opening
/// a busy chat spends, so a row earns its responders by being pointed at, which
/// is the only way anyone selects from it anyway.
private struct Selectable: ViewModifier {
    let on: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if on {
            content.textSelection(.enabled)
        } else {
            content.textSelection(.disabled)
        }
    }
}

/// One person, in the message gutter. Their profile photo once it is here, and
/// initials in a tinted disc until then or for good.
struct Avatar: View {
    let name: String
    let key: String
    let theme: Theme
    var size: CGFloat = Row.gutter

    var body: some View {
        Face(
            id: Avatars.id(of: key),
            name: name,
            tint: theme.mark(for: key),
            size: size,
            part: .whole
        )
        .clipShape(Circle())
    }
}

/// The face beside a chat in the list. A group shows its first two members,
/// half the disc each, the way the Android client does.
private struct ChatAvatar: View {
    let chat: Chat
    let theme: Theme
    var size: CGFloat = 30

    var body: some View {
        disc
            .clipShape(Circle())
            .overlay(alignment: .bottomTrailing) {
                if let alone {
                    PresenceDot(id: alone.id, theme: theme, size: size * 0.34)
                }
            }
    }

    @ViewBuilder
    private var disc: some View {
        if chat.people.count >= 2 {
            HStack(spacing: 0) {
                face(chat.people[0], .left)
                face(chat.people[1], .right)
            }
        } else if let only = chat.people.first {
            face(only, .whole)
        } else {
            // Nobody else in it, or nobody the CLI could name. The chat's
            // own title is then all there is to initial.
            Face(
                id: nil,
                name: chat.title,
                tint: theme.mark(for: chat.id),
                size: size,
                part: .whole
            )
        }
    }

    /// The one other person, when the chat has exactly one. A group gets no
    /// dot: one member's state would stand for everyone's.
    private var alone: Chat.Person? {
        guard chat.isDirect, !chat.isMeeting, chat.people.count == 1 else { return nil }
        return chat.people.first
    }

    @MainActor
    private func face(_ person: Chat.Person, _ part: Face.Part) -> Face {
        Face(
            id: person.id,
            name: person.name.isEmpty ? chat.title : person.name,
            tint: theme.mark(for: person.id),
            size: size,
            part: part
        )
    }
}

/// Someone's availability, in the corner of their face. Nothing is drawn until
/// Teams has said something about them: a contact nobody subscribed to would
/// otherwise look permanently offline.
private struct PresenceDot: View {
    let theme: Theme
    let size: CGFloat

    /// This person's state alone. Watching the whole store is a redraw of every
    /// row in the list each time anyone anywhere goes away.
    @ObservedObject private var slot: Presences.Slot

    @MainActor
    init(id: String, theme: Theme, size: CGFloat) {
        self.theme = theme
        self.size = size
        _slot = ObservedObject(wrappedValue: Presences.shared.slot(of: id))
    }

    @ViewBuilder
    var body: some View {
        if let availability = slot.availability {
            Circle()
                .fill(theme.panel)
                .frame(width: size, height: size)
                .overlay {
                    Circle()
                        .fill(availability.colour)
                        .frame(width: size * 0.72, height: size * 0.72)
                }
                .help(availability.label)
        }
    }
}

/// A face, drawn whole or as one half of a shared disc. Asks for the photo when
/// it appears and falls back to initials for as long as there is none, which
/// for many people is always.
struct Face: View {
    let name: String
    let tint: Color
    let size: CGFloat
    let part: Part

    /// Which part of the disc this face fills. A half shows its own side of the
    /// photo, so two people meet in the middle rather than each being squashed.
    enum Part { case whole, left, right }

    /// The Graph object ID. Nil for a bot, or for a sender nobody named.
    private let id: String?
    /// This person's photo alone. Watching the whole store is a redraw here
    /// every time any other face on screen lands.
    @ObservedObject private var slot: Avatars.Slot

    @MainActor
    init(id: String?, name: String, tint: Color, size: CGFloat, part: Part) {
        self.id = id
        self.name = name
        self.tint = tint
        self.size = size
        self.part = part
        _slot = ObservedObject(wrappedValue: Avatars.shared.slot(of: id))
    }

    var body: some View {
        let _ = Timing.drew("Face")
        content
            .frame(width: width, height: size)
            .clipped()
            .onAppear { if let id { Avatars.shared.want(id) } }
    }

    private var width: CGFloat { part == .whole ? size : size / 2 }

    @ViewBuilder
    private var content: some View {
        if let photo {
            Image(nsImage: photo)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .frame(width: width, alignment: alignment)
        } else {
            tint.opacity(0.20)
                .overlay {
                    Text(initials)
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .foregroundStyle(tint)
                }
        }
    }

    private var photo: NSImage? {
        guard case .ready(let image) = slot.state else { return nil }
        return image
    }

    private var alignment: Alignment {
        switch part {
        case .whole, .left: return .leading
        case .right: return .trailing
        }
    }

    /// Two letters for a whole disc, one for a half, which is too narrow for
    /// more.
    private var initials: String {
        let letters = name.split(whereSeparator: \.isWhitespace)
            .prefix(part == .whole ? 2 : 1)
            .compactMap(\.first)
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }
}

/// The measures of a message's blocks, shared by the rows and the message box, so
/// what you type sits where it will once it is sent.
enum BlockMetrics {
    static let size: CGFloat = 13.5
    /// Between two blocks, and between the lines of one.
    static let gap: CGFloat = 4
    static let leading: CGFloat = 2
    /// One line of text. A blank line is as tall, because in the box the caret
    /// stands on it.
    static let line: CGFloat = 16
    static let corner: CGFloat = 8
    static let code = CGSize(width: 10, height: 7)
    static let card = CGSize(width: 12, height: 9)
    static let dot: CGFloat = 4
    /// From the bottom of the dot down to the baseline.
    static let dotLift: CGFloat = 3
    static let dotGap: CGFloat = 9
    static let number: CGFloat = 18
    static let numberGap: CGFloat = 6
    /// How far a list inside a list is set in.
    static let nested: CGFloat = 18
}

struct BlockView: View {
    let block: HTMLBlock
    let theme: Theme
    /// Every picture of the whole message, handed down so a click on any one of
    /// them opens the viewer with the rest behind it.
    let album: [Picture]

    var body: some View {
        switch block.kind {
        case .paragraph(let runs):
            line(runs)

        case .bullet(let runs):
            HStack(alignment: .firstTextBaseline, spacing: BlockMetrics.dotGap) {
                Circle()
                    .fill(theme.accent.opacity(0.55))
                    .frame(width: BlockMetrics.dot, height: BlockMetrics.dot)
                    .offset(y: -BlockMetrics.dotLift)
                line(runs)
            }
            .padding(.leading, CGFloat(block.level) * BlockMetrics.nested)

        case .numbered(let number, let runs):
            HStack(alignment: .firstTextBaseline, spacing: BlockMetrics.numberGap) {
                Text(number.map { "\($0)." } ?? "")
                    .font(.system(size: Self.size).monospacedDigit())
                    .foregroundStyle(theme.dim)
                    .frame(minWidth: BlockMetrics.number, alignment: .trailing)
                line(runs)
            }
            .padding(.leading, CGFloat(block.level) * BlockMetrics.nested)

        case .code(let source):
            Text(source)
                .font(.system(size: Inline.codeSize, design: .monospaced))
                .foregroundStyle(theme.text)
                .lineSpacing(BlockMetrics.leading)
                .padding(.horizontal, BlockMetrics.code.width)
                .padding(.vertical, BlockMetrics.code.height)
                .background(theme.dim.opacity(0.10), in: Self.box)
                .overlay(Self.box.strokeBorder(theme.dim.opacity(0.25)))

        case .table(let rows):
            TableView(rows: rows, theme: theme, album: album)

        case .gap:
            Color.clear.frame(width: 1, height: BlockMetrics.line)

        case .quote(let author, let quoted):
            HStack(alignment: .top, spacing: 9) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(theme.accent.opacity(0.45))
                    .frame(width: 2)
                VStack(alignment: .leading, spacing: 3) {
                    if !author.isEmpty {
                        Text(author)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.accent)
                    }
                    ForEach(quoted) { inner in
                        BlockView(block: inner, theme: theme, album: album)
                            .font(.system(size: 12))
                            .foregroundStyle(theme.dim)
                    }
                }
            }
            // The bar takes any height, so the row's VStack hands the quote the
            // spare height and squeezes the blocks after it to one line each.
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 2)

        case .card(let inner):
            VStack(alignment: .leading, spacing: BlockMetrics.gap) {
                ForEach(inner) { block in
                    BlockView(block: block, theme: theme, album: album)
                }
            }
            .padding(.horizontal, BlockMetrics.card.width)
            .padding(.vertical, BlockMetrics.card.height)
            .background(theme.rule.opacity(0.35), in: Self.box)
            .overlay(Self.box.strokeBorder(theme.rule))

        case .image(let picture):
            PictureView(picture: picture, theme: theme, album: album)
        }
    }

    private func styled(_ runs: [Inline]) -> Text {
        Inline.spaced(runs).reduce(Text(verbatim: "")) { line, piece in
            let text = piece.run.text(theme)
            return line + (piece.kerning > 0 ? text.kerning(piece.kerning) : text)
        }
    }

    /// One line of a message, with the pointer turned into a hand over any
    /// link in it. The overlay measures; it never draws.
    @ViewBuilder
    private func line(_ runs: [Inline]) -> some View {
        styled(runs)
            .font(.system(size: Self.size))
            .foregroundStyle(theme.text)
            .lineSpacing(BlockMetrics.leading)
            .codeBoxes(runs, size: Self.size, theme: theme)
            // Code alone is a shorter line. Its baseline stays where a word's is.
            .frame(minHeight: runs.contains(where: \.isCode) ? BlockMetrics.line : nil, alignment: .bottom)
            .linkCursor(runs, size: Self.size)
    }

    private static let size = BlockMetrics.size
    private static let box = RoundedRectangle(cornerRadius: BlockMetrics.corner, style: .continuous)
}

extension Inline {
    /// A styled `Text` run. Concatenating these keeps normal text flow and wrapping.
    func text(_ theme: Theme) -> Text {
        switch self {
        case .plain(let s):
            return Text(s)
        case .bold(let s):
            return Text(s).fontWeight(.semibold)
        case .italic(let s):
            return Text(s).italic()
        case .code(let s):
            return Text(s).font(.system(size: Self.codeSize, design: .monospaced))
        case .link(let s, _):
            // A `Text` only carries a link through an `AttributedString`, and
            // the colour has to travel with it or the accent is lost.
            guard let url = destination else {
                return Text(s).foregroundColor(theme.accent).underline()
            }
            var run = AttributedString(s)
            run.link = url
            run.foregroundColor = theme.accent
            run.underlineStyle = .single
            return Text(run)
        case .attachment(let s):
            return Text("🖼 \(s)").foregroundColor(theme.dim)
        case .tinted(let s, let tint):
            var text = Text(s).font(.system(
                size: tint.points(base: 13.5), weight: tint.bold ? .semibold : .regular
            ))
            if tint.italic { text = text.italic() }
            if tint.underline { text = text.underline() }
            if tint.strike { text = text.strikethrough() }
            if let color = tint.color.flatMap(theme.legible) { text = text.foregroundColor(color) }
            return text
        }
    }
}

/// An .eml shared to the chat, drawn as the email it holds, the way Teams
/// does. A click unfolds the whole text; Mail is a button of its own.
private struct EmailCard: View {
    let email: Email
    let download: Conversation.Download?
    let theme: Theme
    let open: () -> Void

    @State private var hovered = false
    @State private var unfolded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "envelope")
                    .font(.system(size: 14))
                    .foregroundStyle(theme.accent)
                    .frame(width: 16)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(email.subject.isEmpty ? "No subject" : email.subject)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.text)
                    Text(byline)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.dim)
                        .lineLimit(1)
                    text.padding(.top, 2)
                    footer.padding(.top, 4)
                }
                // Laid out at its full height: proposed less, the words ran
                // out below the card's background.
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: unfolded ? Row.column : 480, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(theme.accent.opacity(hovered && !unfolded ? 0.12 : 0.06))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(theme.accent.opacity(0.22), lineWidth: 1)
                    }
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            // Folded only: unfolded, a click is how a selection starts.
            .onTapGesture { if !unfolded, more { unfolded = true } }

            if case .failed(let why) = download {
                Text(why)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: 0xE05561))
                    .textSelection(.enabled)
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private var text: some View {
        if unfolded, !email.body.isEmpty {
            Text(email.body)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.text)
                .textSelection(.enabled)
        } else if !email.preview.isEmpty {
            Text(email.preview)
                .font(.system(size: 12))
                .foregroundStyle(theme.dim)
                .lineLimit(3)
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if more {
                link(unfolded ? "Show less" : "Show the whole email") { unfolded.toggle() }
            }
            link("Open in Mail", act: open)
            if download == .working {
                ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 12, height: 12)
            }
        }
    }

    private func link(_ title: String, act: @escaping () -> Void) -> some View {
        Button(title, action: act)
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(theme.accent)
    }

    /// Whether unfolding shows anything. Without it, a click would widen the
    /// card and leave no way to fold it back.
    private var more: Bool { email.body.count > email.preview.count }

    private var byline: String {
        let date = email.date.map { $0.formatted(date: .abbreviated, time: .shortened) }
        return [email.from.isEmpty ? nil : email.from, date].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A document shared in a message. Clicking fetches it and shows it in Finder.
struct AttachmentView: View {
    let file: Attachment
    let download: Conversation.Download?
    let theme: Theme
    var help = "Download and show in Finder"
    let reveal: () -> Void

    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.accent)
                    .opacity(download == .working ? 0 : 1)
                    .frame(width: 15)
                    // Over the icon, so the chip keeps its size while it loads.
                    .overlay {
                        if download == .working {
                            ProgressView().controlSize(.small).scaleEffect(0.75)
                        }
                    }
                Text(file.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                if !file.kind.isEmpty {
                    Text(file.kind.uppercased())
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.dim)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background {
                            RoundedRectangle(cornerRadius: 4).fill(theme.dim.opacity(0.14))
                        }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(theme.accent.opacity(hovered ? 0.12 : 0.06))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(theme.accent.opacity(0.22), lineWidth: 1)
                    }
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .onTapGesture(perform: reveal)
            .help(help)

            if case .failed(let why) = download {
                Text(why)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: 0xE05561))
                    .textSelection(.enabled)
            }
        }
        .padding(.top, 2)
    }

    /// A rough family, so a document does not look like a picture.
    private var symbol: String {
        switch file.kind.lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "webp": return "photo"
        case "pdf": return "doc.richtext"
        case "zip", "7z", "rar", "gz": return "doc.zipper"
        case "xlsx", "xls", "csv": return "tablecells"
        case "pptx", "ppt": return "rectangle.on.rectangle"
        case "docx", "doc": return "doc.text"
        case "mp4", "mov", "avi": return "film"
        case "eml", "msg": return "envelope"
        default: return "paperclip"
        }
    }
}

/// An image shared as a file, drawn like one pasted in. The chip comes back
/// when the bytes cannot be fetched, so the file can still be saved.
private struct FilePicture: View {
    let picture: Picture
    let file: Attachment
    let download: Conversation.Download?
    let theme: Theme
    let album: [Picture]
    let reveal: () -> Void

    @ObservedObject private var slot: Pictures.Slot

    init(
        picture: Picture, file: Attachment, download: Conversation.Download?,
        theme: Theme, album: [Picture], reveal: @escaping () -> Void
    ) {
        self.picture = picture
        self.file = file
        self.download = download
        self.theme = theme
        self.album = album
        self.reveal = reveal
        _slot = ObservedObject(wrappedValue: Pictures.shared.slot(of: picture))
    }

    var body: some View {
        if case .failed = slot.state {
            AttachmentView(file: file, download: download, theme: theme, reveal: reveal)
        } else {
            PictureView(picture: picture, theme: theme, album: album)
                .contextMenu { Button("Download and show in Finder", action: reveal) }
        }
    }
}

/// A message you typed, before Teams has handed the real one back. The same
/// row as any other, one shade quieter, until it settles or fails.
private struct PendingView: View {
    let entry: Pending
    let author: String
    let key: String
    let heads: Bool
    let theme: Theme
    let retry: () -> Void
    let discard: () -> Void

    @State private var hovered = false

    var body: some View {
        // Worked out once for the row. A computed property would be walked
        // again for every block, because the loop reads it once per block.
        let album = HTMLBlock.pictures(in: entry.blocks)
        HStack(alignment: .top, spacing: Row.gap) {
            if heads {
                Avatar(name: author.isEmpty ? "You" : author, key: key, theme: theme)
                    .padding(.top, Row.faceDrop)
            } else {
                Color.clear.frame(width: Row.gutter, height: Row.line)
            }
            VStack(alignment: .leading, spacing: 3) {
                if heads {
                    Text(author.isEmpty ? "You" : author)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.mark(for: key))
                }
                VStack(alignment: .leading, spacing: BlockMetrics.gap) {
                    ForEach(entry.blocks) { block in
                        BlockView(block: block, theme: theme, album: album)
                    }
                    ForEach(entry.files) { file in
                        AttachmentView(file: file, download: nil, theme: theme, help: "Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: file.source)])
                        }
                    }
                }
                .opacity(entry.failure == nil ? 0.55 : 1)

                if let failure = entry.failure {
                    HStack(spacing: 10) {
                        Text("Not sent. \(failure)")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0xE05561))
                            .textSelection(.enabled)
                        Button("Try again", action: retry)
                        Button("Discard", action: discard)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: Row.column, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Row.side)
        .padding(.top, heads ? 9 : Row.above)
        .padding(.bottom, Row.below)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { Row.wash(hovered ? theme.hover : nil, heads: heads) }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .textSelection(.enabled)
    }
}

/// A chat row before the list has arrived, so the window has its shape from the
/// first frame.
struct Placeholder: View {
    let theme: Theme

    var body: some View {
        HStack(spacing: 9) {
            Circle().frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 5) {
                RoundedRectangle(cornerRadius: 3).frame(width: 120, height: 9)
                RoundedRectangle(cornerRadius: 3).frame(width: 68, height: 7)
            }
        }
        .modifier(Pulse(theme: theme))
        .padding(.horizontal, 25)
        .padding(.vertical, 8)
    }
}

/// The breath a placeholder takes. Shared, so the chat list and the message
/// area wait in the same way rather than in two.
private struct Pulse: ViewModifier {
    let theme: Theme
    @State private var lit = false

    func body(content: Content) -> some View {
        content
            .foregroundStyle(theme.dim.opacity(lit ? 0.22 : 0.1))
            .onAppear {
                withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) { lit = true }
            }
    }
}

/// The shape of a conversation that has not arrived. Rows of the message list,
/// so opening a chat moves the window rather than emptying it.
private struct MessageSkeleton: View {
    let theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Self.lines.enumerated()), id: \.offset) { _, widths in
                HStack(alignment: .top, spacing: Row.gap) {
                    Circle().frame(width: Row.gutter, height: Row.gutter)
                    // Bars as wide as they say up to the room there is, so a
                    // narrow window shortens them rather than cutting them.
                    VStack(alignment: .leading, spacing: 5) {
                        RoundedRectangle(cornerRadius: 3).frame(maxWidth: 92).frame(height: 8)
                        ForEach(Array(widths.enumerated()), id: \.offset) { _, width in
                            RoundedRectangle(cornerRadius: 3).frame(maxWidth: width).frame(height: 10)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, Row.side)
                .padding(.top, 9)
            }
        }
        .modifier(Pulse(theme: theme))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Lines of different lengths. A column of equal bars reads as a table.
    private static let lines: [[CGFloat]] = [[330, 186], [242], [404, 297, 148], [205, 352]]
}

/// Whether the push stream is up, said quietly.
private struct StreamLight: View {
    @ObservedObject var stream: Stream
    let theme: Theme
    let resync: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(colour).frame(width: 5, height: 5)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(theme.dim)
            if stream.lost {
                Button("resync", action: resync)
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .help("The push socket dropped events")
            }
        }
    }

    private var colour: Color {
        switch stream.status {
        case .live: return Color(hex: 0x4CAF7D)
        case .connecting, .waiting: return Color(hex: 0xD8A657)
        case .failed: return Color(hex: 0xE05561)
        case .idle: return theme.dim
        }
    }

    private var label: String {
        switch stream.status {
        case .idle: return "off"
        case .connecting: return "connecting"
        case .live: return "live"
        case .waiting(let seconds): return "reconnecting in \(seconds)s"
        case .failed(let why): return why
        }
    }
}

/// The whole window when there is nothing to show yet.
/// The sign-in screen. Microsoft's device-code flow in three steps: take a
/// code, paste it in a browser, come back signed in.
private struct SignInView: View {
    @ObservedObject var model: SignIn
    let theme: Theme
    let signedIn: @MainActor @Sendable () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("Sign in to Teams")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(theme.text)

            switch model.step {
            case .idle:
                detail("Microsoft asks for a code in your browser, then this window fills itself in.")
                Action("Sign in with Microsoft", theme: theme) {
                    model.begin(finished: signedIn)
                }
            case .starting:
                ProgressView().controlSize(.small)
                detail("Asking Microsoft for a code.")
            case .waiting(let code):
                detail("Your browser is opening. Paste this code there, then sign in with "
                    + "your work account. The code is on your clipboard too.")
                Text(code.user)
                    .font(.system(size: 26, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.accent)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background {
                        RoundedRectangle(cornerRadius: 9).fill(theme.panel.opacity(0.6))
                    }
                HStack(spacing: 10) {
                    Action("Open browser again", theme: theme) { model.openBrowser() }
                    Action(model.copied ? "Copied" : "Copy code", theme: theme, quiet: true) {
                        model.copyCode()
                    }
                }
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for you to authorise it")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.dim)
                }
                Button("Cancel") { model.cancel() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.dim)
            case .done:
                ProgressView().controlSize(.small)
                detail("Signed in. Loading your chats.")
            case .failed(let why):
                Text(why)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(hex: 0xE05561))
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 420)
                Action("Try again", theme: theme) { model.begin(finished: signedIn) }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(theme.dim)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
    }
}

/// The one button shape this window uses: filled for the step to take, outlined
/// for the one beside it.
private struct Action: View {
    let title: String
    let theme: Theme
    var quiet = false
    let act: () -> Void

    init(_ title: String, theme: Theme, quiet: Bool = false, act: @escaping () -> Void) {
        self.title = title
        self.theme = theme
        self.quiet = quiet
        self.act = act
    }

    var body: some View {
        Button(action: act) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(quiet ? theme.text : Color.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(quiet ? theme.panel.opacity(0.7) : theme.accent)
                }
        }
        .buttonStyle(.plain)
    }
}

private struct Notice: View {
    let title: String
    let detail: String?
    let command: String?
    let theme: Theme

    var body: some View {
        VStack(spacing: 12) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(theme.text)
            if let detail {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.dim)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            if let command {
                Text(command)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(theme.accent)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background {
                        RoundedRectangle(cornerRadius: 7).fill(theme.panel.opacity(0.6))
                    }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Lets the header strip drag the window now that the title bar is hidden, and
/// reports where the traffic lights end so the title never sits under them.
private struct WindowDragArea: NSViewRepresentable {
    let lights: (CGFloat) -> Void

    final class DragView: NSView {
        var report: ((CGFloat) -> Void)?
        private var watching: NSObjectProtocol?

        override var mouseDownCanMoveWindow: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let watching {
                NotificationCenter.default.removeObserver(watching)
                self.watching = nil
            }
            measure()
            guard let window else { return }
            // Full screen takes the buttons away and coming back returns them,
            // and both arrive as a resize.
            watching = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.measure() } }
        }

        private func measure() {
            guard let button = window?.standardWindowButton(.zoomButton) else { return }
            let edge = button.convert(button.bounds, to: nil).maxX
            // Never inside the layout pass that asked for it.
            Task { @MainActor in self.report?(edge) }
        }
    }

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.report = lights
        return view
    }

    func updateNSView(_ view: DragView, context: Context) { view.report = lights }
}

/// The reactions under a message. Clicking one adds yours, or takes it back.
private struct ReactionsRow: View {
    let reactions: [Reaction]
    let names: [String: String]
    let theme: Theme
    let toggle: (String) -> Void

    var body: some View {
        // Wrapped rather than one line: a popular message collects a dozen.
        FlowRow(spacing: 4) {
            ForEach(reactions) { reaction in
                ReactionChip(
                    reaction: reaction,
                    who: who(reaction),
                    theme: theme,
                    tap: { toggle(reaction.key) }
                )
            }
        }
        .padding(.top, 3)
    }

    /// Who reacted, named where the conversation knows them. A tooltip rather
    /// than a line of its own: a busy message would otherwise be all names.
    private func who(_ reaction: Reaction) -> String {
        let people = reaction.who.map { names[$0] ?? Avatars.id(of: $0) ?? $0 }
        return people.joined(separator: ", ")
    }
}

/// One reaction: its emoji or emote image, and how many people used it.
private struct ReactionChip: View {
    let reaction: Reaction
    let who: String
    let theme: Theme
    let tap: () -> Void

    @State private var hovered = false

    var body: some View {
        let _ = Timing.drew("ReactionChip")
        // A button rather than a tap gesture: the message row enables text
        // selection, and that swallows a plain tap on anything inside it.
        Button(action: tap) {
            HStack(spacing: 4) {
                symbol
                if reaction.count > 1 {
                    Text("\(reaction.count)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(reaction.mine ? theme.accent : theme.dim)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(theme.accent.opacity(reaction.mine ? 0.16 : hovered ? 0.10 : 0.06))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(
                                theme.accent.opacity(reaction.mine ? 0.45 : 0), lineWidth: 1
                            )
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(who.isEmpty ? label : "\(label) · \(who)")
    }

    @ViewBuilder
    private var symbol: some View {
        if let emote = reaction.emote {
            EmoteView(objectID: emote, name: Emote.name(of: reaction.key) ?? "", theme: theme)
        } else {
            Text(Emoji.shared.character(of: reaction.key) ?? reaction.key)
                .font(.system(size: 12.5))
        }
    }

    /// What the tooltip calls it. A custom emote has the tenant's own name;
    /// a key nothing knows is shown as itself rather than as nothing.
    private var label: String {
        Emote.name(of: reaction.key) ?? Emoji.shared.character(of: reaction.key)
            ?? reaction.key
    }
}

/// A custom emote's image. Asks for it when it appears, and falls back to the
/// tenant's name for it while there is none.
private struct EmoteView: View {
    let objectID: String
    let name: String
    let theme: Theme

    /// This emote alone. Watching the whole store is a redraw here every time
    /// any other emote on screen lands.
    @ObservedObject private var slot: Emotes.Slot

    @MainActor
    init(objectID: String, name: String, theme: Theme) {
        self.objectID = objectID
        self.name = name
        self.theme = theme
        _slot = ObservedObject(wrappedValue: Emotes.shared.slot(of: objectID))
    }

    /// Cap height of the text beside it, so a chip with an emote and a chip
    /// with an emoji are the same height.
    private static let side: CGFloat = 15

    var body: some View {
        let _ = Timing.drew("EmoteView")
        content.onAppear { Emotes.shared.want(objectID) }
    }

    @ViewBuilder
    private var content: some View {
        switch slot.state {
        case .ready(let image):
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: Self.side, height: Self.side)
                .accessibilityLabel(name)
        case .missing:
            Text(name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.text)
        case .loading:
            RoundedRectangle(cornerRadius: 3)
                .fill(theme.dim.opacity(0.14))
                .frame(width: Self.side, height: Self.side)
        }
    }
}

/// What you can react with: Teams' own six, then the custom emotes this
/// account has been seen using.
///
/// Deliberately small. Teams' picker searches sixteen hundred emoji and every
/// tenant emote; this is the handful anyone actually clicks.
private struct ReactionPicker: View {
    let theme: Theme
    let pick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowRow(spacing: 4) {
                ForEach(Emoji.quick, id: \.self) { key in
                    Button { pick(key) } label: {
                        Text(Emoji.shared.character(of: key) ?? key)
                            .font(.system(size: 19))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .help(key)
                }
            }

            if !emotes.isEmpty {
                Divider().overlay(theme.rule)
                Text("Custom")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(theme.dim)
                FlowRow(spacing: 4) {
                    ForEach(emotes, id: \.self) { key in
                        Button { pick(key) } label: {
                            EmoteView(
                                objectID: Emote.objectID(of: key) ?? "",
                                name: Emote.name(of: key) ?? "",
                                theme: theme
                            )
                            .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain)
                        .help(Emote.name(of: key) ?? key)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 232)
    }

    /// Teams serves no list of a tenant's emotes, so these are the ones that
    /// have turned up on messages this account has read.
    private var emotes: [String] { Emotes.shared.known }
}

/// A row that wraps onto the next line when it runs out of width. SwiftUI has
/// no such stack on macOS 14, and reactions are exactly the case that needs one.
struct FlowRow: Layout {
    var spacing: CGFloat = 4

    /// Every chip measured once. SwiftUI asks for a size before it places
    /// anything, and more than once when the width is still being decided.
    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func updateCache(_ cache: inout [CGSize], subviews: Subviews) {
        cache = makeCache(subviews: subviews)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = Self.rows(cache, within: width, spacing: spacing)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: min(width, rows.map(\.width).max() ?? 0), height: height)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]
    ) {
        let sizes = cache
        let rows = Self.rows(sizes, within: bounds.width, spacing: spacing)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for index in row.items {
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - sizes[index].height) / 2),
                    proposal: ProposedViewSize(sizes[index])
                )
                x += sizes[index].width + spacing
            }
            y += row.height + spacing
        }
    }

    /// Nil, so the row is aligned by its bounds. The default answer is worked
    /// out by placing every chip, and a parent aligned on a text baseline asks
    /// for it on every layout pass.
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Subviews, cache: inout [CGSize]
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Subviews, cache: inout [CGSize]
    ) -> CGFloat? { nil }

    /// One line of the flow: which items are on it and how big it is.
    struct Line {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    /// How the items fall into lines. A value, so the rule is testable without
    /// a window.
    static func rows(_ sizes: [CGSize], within width: CGFloat, spacing: CGFloat) -> [Line] {
        var lines: [Line] = []
        // Most flows are one line, and this runs on every layout pass.
        lines.reserveCapacity(4)
        var line = Line()
        line.items.reserveCapacity(sizes.count)
        for (index, size) in sizes.enumerated() {
            let next = line.items.isEmpty ? size.width : line.width + spacing + size.width
            if !line.items.isEmpty, next > width {
                lines.append(line)
                line = Line()
            }
            line.width = line.items.isEmpty ? size.width : line.width + spacing + size.width
            line.height = max(line.height, size.height)
            line.items.append(index)
        }
        if !line.items.isEmpty { lines.append(line) }
        return lines
    }
}
