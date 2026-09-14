import AppKit
import SwiftUI

/// Turns the pointer into a hand over a link.
///
/// A paragraph is one `Text` built by concatenating runs, which is what keeps
/// the line breaking right, and a `Text` never says where inside it a link
/// ended up. So the same runs are laid out again with TextKit, and the pointer
/// is compared against the rectangles that fall out.
///
/// An overlay registering cursor rects cannot do this: AppKit delivers a cursor
/// update by hit testing, so a view transparent to the mouse is never asked,
/// and one that is not transparent takes the clicks and the selection with it.
struct LinkCursor: ViewModifier {
    let runs: [Inline]
    let size: CGFloat

    /// Held in a class behind `@State`, not in the state itself. The pointer
    /// moves many times a second, and a state change would ask SwiftUI for the
    /// window's content size and lay the whole message list out for each one.
    @State private var text = Measured()

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { text.measure(at: proxy.size.width, runs: runs, size: size) }
                        .onChange(of: proxy.size.width) { _, width in
                            text.measure(at: width, runs: runs, size: size)
                        }
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    text.pointer(at: point)
                case .ended:
                    text.left()
                @unknown default:
                    text.left()
                }
            }
            .onDisappear { text.left() }
    }

    /// One paragraph's link rectangles, and whether the hand is currently ours.
    @MainActor
    final class Measured {
        private var rects: [NSRect] = []
        private var width: CGFloat = -1
        /// Pushed, so leaving restores whatever the cursor was before — an
        /// I-beam over selectable text, most of the time.
        private var pushed = false

        func measure(at width: CGFloat, runs: [Inline], size: CGFloat) {
            guard width != self.width else { return }
            self.width = width
            rects = LinkCursor.rects(runs, size: size, width: width)
        }

        func pointer(at point: CGPoint) {
            let over = rects.contains { $0.contains(point) }
            guard over != pushed else { return }
            pushed = over
            if over {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }

        /// The pointer left, or the row did. Either way the hand goes back.
        func left() {
            guard pushed else { return }
            pushed = false
            NSCursor.pop()
        }
    }

    /// Whether a paragraph has anything worth measuring. Laying text out twice
    /// is only worth it for the few messages that carry a link.
    static func wanted(in runs: [Inline]) -> Bool {
        runs.contains { $0.destination != nil }
    }

    /// Where each link sits, in the text's own coordinates. A link that wraps
    /// gets one rectangle per line.
    static func rects(_ runs: [Inline], size: CGFloat, width: CGFloat) -> [NSRect] {
        guard width > 0 else { return [] }
        let storage = NSTextStorage(attributedString: attributed(runs, size: size))
        let layout = NSLayoutManager()
        let container = NSTextContainer(
            size: NSSize(width: width, height: .greatestFiniteMagnitude)
        )
        // SwiftUI puts no padding inside its own text, so neither does this.
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)

        var found: [NSRect] = []
        for range in ranges(of: runs) {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layout.enumerateEnclosingRects(
                forGlyphRange: glyphs,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: container
            ) { rect, _ in
                found.append(rect)
            }
        }
        return found
    }

    /// The character ranges the links occupy, counted the way the string is
    /// built below so the two cannot drift apart.
    private static func ranges(of runs: [Inline]) -> [NSRange] {
        var ranges: [NSRange] = []
        var at = 0
        for run in runs {
            let length = (body(of: run) as NSString).length
            if run.destination != nil { ranges.append(NSRange(location: at, length: length)) }
            at += length
        }
        return ranges
    }

    /// The runs as one string, in the fonts `Inline.text` draws them in. Only
    /// the metrics matter here, so colour and underline are left out.
    private static func attributed(_ runs: [Inline], size: CGFloat) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        let whole = NSMutableAttributedString()
        for run in runs {
            whole.append(NSAttributedString(
                string: body(of: run),
                attributes: [.font: font(for: run, size: size), .paragraphStyle: paragraph]
            ))
        }
        return whole
    }

    private static func font(for run: Inline, size: CGFloat) -> NSFont {
        switch run {
        case .bold:
            return .systemFont(ofSize: size, weight: .semibold)
        case .italic:
            return NSFontManager.shared.convert(
                .systemFont(ofSize: size), toHaveTrait: .italicFontMask
            )
        case .code:
            return .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        case .plain, .link, .attachment:
            return .systemFont(ofSize: size)
        }
    }

    /// What the run draws as. An attachment draws its marker too, and a
    /// rectangle measured without it would sit to the left of the words.
    private static func body(of run: Inline) -> String {
        if case .attachment(let name) = run { return "🖼 \(name)" }
        return run.body
    }
}

extension View {
    /// Turns the pointer into a hand over any link in this line of a message.
    @ViewBuilder
    func linkCursor(_ runs: [Inline], size: CGFloat) -> some View {
        if LinkCursor.wanted(in: runs) {
            modifier(LinkCursor(runs: runs, size: size))
        } else {
            self
        }
    }
}
