import AppKit
import Combine
import SwiftUI

/// Where the banners sit. Every number here is decided rather than measured, so
/// the panel can be sized and placed without asking SwiftUI what it drew.
enum Banner {
    static let width: CGFloat = 340
    static let card: CGFloat = 64
    static let gap: CGFloat = 8
    /// Off the corner of the screen, clear of the menu bar.
    static let margin: CGFloat = 14
    static let radius: CGFloat = 12
    /// How much of the theme's own colour goes over the blur.
    ///
    /// Much less than the window uses. The window is a page you read for
    /// minutes and its wash is what keeps a bright wallpaper off the text; a
    /// card carries two lines for five seconds, and thinning it is the whole
    /// difference between frosted glass and a grey box.
    static let wash = 0.26
    /// How long a card takes to slide in or fade out.
    static let ease: TimeInterval = 0.28

    static func height(for count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * card + CGFloat(count - 1) * gap
    }

    /// The top right of a screen's usable area.
    static func frame(in visible: CGRect, for count: Int) -> CGRect {
        let tall = height(for: count)
        return CGRect(
            x: visible.maxX - width - margin,
            y: visible.maxY - tall - margin,
            width: width,
            height: tall
        )
    }

    /// Which display to use: the one named, or the first, which is the one
    /// holding the menu bar. A display that has been unplugged falls back to it
    /// rather than putting the banner nowhere.
    static func chosen(_ name: String?, among names: [String]) -> Int {
        guard let name, let at = names.firstIndex(of: name) else { return 0 }
        return at
    }
}

/// The floating panel the banners are drawn in.
///
/// A panel of our own rather than a system notification, because macOS decides
/// which display one of those lands on and this has to stay off a shared screen.
/// It joins every space and floats over a fullscreen app, which is the call you
/// want it during.
@MainActor
final class BannerWindow {
    private let notifier: Notifier
    private let panel: NSPanel
    /// How many cards the panel is currently sized for, which trails the model
    /// while a card is fading out.
    private var shown = 0
    private var sinks: Set<AnyCancellable> = []

    init(notifier: Notifier = .shared) {
        self.notifier = notifier
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Banner.width, height: Banner.card),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        // Over a fullscreen call, and on whichever space you are in when the
        // message lands.
        panel.collectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
        ]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // No shadow. macOS traces one from the alpha of what is drawn, so each
        // card in the stack is an island with a shadow of its own, and the card
        // below sits in it — through glass this thin, that reads as a grey
        // second card. The hairline round each card is what separates them.
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = NSHostingView(rootView: BannerStack(notifier: notifier))

        notifier.$showing
            .map(\.count)
            .removeDuplicates()
            .sink { [weak self] in self?.changed(to: $0) }
            .store(in: &sinks)
        // Unplugging the display the banner was pinned to, or choosing another.
        notifier.$screen.map { _ in }
            .merge(with: notifier.$screens.map { _ in })
            .sink { [weak self] in self?.place() }
            .store(in: &sinks)
    }

    private func changed(to count: Int) {
        defer { shown = count }
        guard count > 0 else {
            // The panel outlives the last card by the length of its fade.
            after(Banner.ease) { [weak self] in
                guard let self, notifier.showing.isEmpty else { return }
                panel.orderOut(nil)
                shown = 0
            }
            return
        }
        // Growing, the panel has to be tall enough before the card slides into
        // it. Shrinking, it has to stay tall until the card has gone.
        if count > shown {
            place(for: count)
            panel.orderFrontRegardless()
        } else {
            after(Banner.ease) { [weak self] in self?.place() }
        }
    }

    /// Positions the panel for what is on screen now.
    private func place(for count: Int? = nil) {
        let count = count ?? notifier.showing.count
        guard count > 0 else { return }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let at = Banner.chosen(notifier.screen, among: screens.map(\.localizedName))
        let screen = screens[min(at, screens.count - 1)]
        panel.setFrame(Banner.frame(in: screen.visibleFrame, for: count), display: true)
    }

    private func after(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        Task {
            try? await Task.sleep(for: .seconds(delay))
            work()
        }
    }
}

/// The cards themselves, newest at the bottom.
private struct BannerStack: View {
    @ObservedObject var notifier: Notifier
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: Banner.gap) {
            ForEach(notifier.showing) { nudge in
                BannerCard(nudge: nudge, theme: .of(scheme), notifier: notifier)
                    // A fade, not a slide. The blur behind a card is an AppKit
                    // view, and it does not follow a moving SwiftUI frame: the
                    // words arrive a moment before the card they sit on.
                    .transition(.opacity)
            }
        }
        .frame(width: Banner.width, alignment: .top)
        .animation(.easeOut(duration: Banner.ease), value: notifier.showing)
        // Nothing disappears under the pointer while you are reading it.
        .onHover { notifier.hold($0) }
    }
}

private struct BannerCard: View {
    let nudge: Nudge
    let theme: Theme
    @ObservedObject var notifier: Notifier

    @State private var over = false

    var body: some View {
        HStack(spacing: 10) {
            if nudge.chat == nil {
                Image(systemName: "calendar")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(theme.accent.opacity(0.16)))
            } else {
                Avatar(name: nudge.who, key: nudge.key, theme: theme, size: 32)
            }
            VStack(alignment: .leading, spacing: 1) {
                name
                Text(nudge.body)
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.dim)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(width: Banner.width, height: Banner.card, alignment: .leading)
        .background(background)
        .overlay(alignment: .topTrailing) { close }
        .contentShape(shape)
        .onTapGesture { notifier.open(nudge) }
        .onHover { over = $0 }
    }

    private var name: some View {
        HStack(spacing: 5) {
            Text(nudge.who)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.text)
                .lineLimit(1)
            if let group = nudge.group {
                Text(group)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.dim)
                    .lineLimit(1)
            }
        }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Banner.radius, style: .continuous)
    }

    private var background: some View {
        ZStack {
            Glass(material: .popover)
            theme.background.opacity(Banner.wash)
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(theme.rule, lineWidth: 1) }
    }

    @ViewBuilder
    private var close: some View {
        if over {
            Button(action: { notifier.dismiss(nudge.id) }) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme.dim)
                    .padding(5)
                    .background(Circle().fill(theme.panel))
            }
            .buttonStyle(.plain)
            .padding(5)
        }
    }
}
