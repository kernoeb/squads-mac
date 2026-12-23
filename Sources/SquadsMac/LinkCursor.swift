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
                        .onAppear { text.width = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, width in text.width = width }
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    // The runs come from the closure, which SwiftUI rebuilds
                    // with the row: a row the list recycled for another message
                    // would otherwise be felt through the old one's links.
                    text.pointer(at: point, runs: runs, size: size)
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
        /// What the rectangles below were worked out from. All three move: the
        /// window is resized, a message is edited, and a row is handed to
        /// another message when the list recycles it.
        private var rects: [NSRect] = []
        private var runs: [Inline] = []
        private var size: CGFloat = 0
        private var measuredFor: CGFloat = -1
        /// What this line last asked for. Selectable text sets an I-beam from
        /// the same mouse event, so the two are in a race and the last one to
        /// run wins.
        private enum Want { case nothing, hand, text }
        private var want = Want.nothing

        /// Set by the layout, read when the pointer arrives.
        var width: CGFloat = 0

        /// What the pointer is compared against. Read by the tests: the cache
        /// going stale is what this whole class gets wrong when it is wrong.
        var rectsForTesting: [NSRect] { rects }

        func measure(runs: [Inline], size: CGFloat) {
            guard width != measuredFor || runs != self.runs || size != self.size else { return }
            measuredFor = width
            self.runs = runs
            self.size = size
            rects = LinkCursor.rects(runs, size: size, width: width)
        }

        func pointer(at point: CGPoint, runs: [Inline], size: CGFloat) {
            measure(runs: runs, size: size)
            ask(rects.contains { $0.contains(point) } ? .hand : .text)
        }

        /// The pointer left this line, or the row did.
        func left() {
            guard want != .nothing else { return }
            want = .nothing
            NSCursor.arrow.set()
        }

        private func ask(_ wanted: Want) {
            want = wanted
            switch wanted {
            case .hand:
                NSCursor.pointingHand.set()
                // Setting it once is not enough. Selectable text sets its
                // I-beam while handling the same event, and the line the
                // pointer just left sets an arrow, both after this. Asking
                // again once the event is done is what makes this the last
                // word.
                Task { @MainActor in
                    guard self.want == .hand else { return }
                    NSCursor.pointingHand.set()
                }
            case .text:
                NSCursor.iBeam.set()
            case .nothing:
                NSCursor.arrow.set()
            }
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
        laidOut(runs, size: size, width: width) { layout, container in
            var found: [NSRect] = []
            for range in ranges(of: runs, where: { $0.destination != nil }) {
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
    }

    /// The box behind each run of inline code, one per line it wraps over.
    /// Set from the baseline, so a taller run on the line does not stretch it.
    static func codeBoxes(_ runs: [Inline], size: CGFloat, width: CGFloat) -> [NSRect] {
        let font = NSFont.monospacedSystemFont(ofSize: Inline.codeSize, weight: .regular)
        return laidOut(runs, size: size, width: width) { layout, container in
            var found: [NSRect] = []
            for range in ranges(of: runs, where: \.isCode) {
                found += codeBoxes(range, font: font, in: layout, container)
            }
            return found
        }
    }

    /// The boxes of one run of code already laid out, here or in the message box.
    static func codeBoxes(
        _ range: NSRange, font: NSFont, in layout: NSLayoutManager, _ container: NSTextContainer
    ) -> [NSRect] {
        var found: [NSRect] = []
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        layout.enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, onLine, _ in
            let part = NSIntersectionRange(glyphs, onLine)
            guard part.length > 0 else { return }
            let rect = layout.boundingRect(forGlyphRange: part, in: container)
            let baseline = line.minY + layout.location(forGlyphAt: part.location).y
            // The last character's kerning is already the right padding.
            let ends = NSMaxRange(part) == NSMaxRange(glyphs)
            found.append(NSRect(
                x: rect.minX - Inline.codePadding,
                y: baseline - font.ascender - 0.5,
                width: rect.width + Inline.codePadding * (ends ? 1 : 2),
                height: font.ascender - font.descender + 1
            ))
        }
        return found
    }

    private static func laidOut(
        _ runs: [Inline], size: CGFloat, width: CGFloat,
        _ read: (NSLayoutManager, NSTextContainer) -> [NSRect]
    ) -> [NSRect] {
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
        // The layout manager does not retain its storage.
        return withExtendedLifetime(storage) { read(layout, container) }
    }

    /// The character ranges the wanted runs occupy, counted the way the string is
    /// built below so the two cannot drift apart.
    private static func ranges(of runs: [Inline], where wanted: (Inline) -> Bool) -> [NSRange] {
        var ranges: [NSRange] = []
        var at = 0
        for run in runs {
            let length = (body(of: run) as NSString).length
            if wanted(run) { ranges.append(NSRange(location: at, length: length)) }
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
        for (run, kerning) in Inline.spaced(runs) {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font(for: run, size: size), .paragraphStyle: paragraph,
            ]
            if kerning > 0 { attributes[.kern] = kerning }
            whole.append(NSAttributedString(string: body(of: run), attributes: attributes))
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
            return .monospacedSystemFont(ofSize: Inline.codeSize, weight: .regular)
        case .tinted(_, let tint):
            let font = NSFont.systemFont(
                ofSize: tint.points(base: size), weight: tint.bold ? .semibold : .regular
            )
            guard tint.italic else { return font }
            return NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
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

extension Inline {
    static let codeSize: CGFloat = 12.5
    static let codePadding: CGFloat = 4

    var isCode: Bool {
        if case .code = self { return true }
        return false
    }

    /// The runs with the kerning that makes room for the box around code.
    /// Kerning rather than spaces, which would be copied along with the code.
    static func spaced(_ runs: [Inline]) -> [(run: Inline, kerning: CGFloat)] {
        var out: [(run: Inline, kerning: CGFloat)] = []
        for (at, run) in runs.enumerated() {
            let beforeCode = at + 1 < runs.count && runs[at + 1].isCode
            switch run {
            case .code(let s) where !s.isEmpty:
                if s.count > 1 { out.append((.code(String(s.dropLast())), 0)) }
                out.append((.code(String(s.suffix(1))), codePadding))
            case .plain(let s) where beforeCode && !s.isEmpty:
                if s.count > 1 { out.append((.plain(String(s.dropLast())), 0)) }
                out.append((.plain(String(s.suffix(1))), codePadding))
            default:
                out.append((run, 0))
            }
        }
        return out
    }
}

/// The boxes behind the inline code of one paragraph.
private struct CodeBoxes: View {
    let runs: [Inline]
    let size: CGFloat
    let theme: Theme

    var body: some View {
        GeometryReader { proxy in
            let boxes = Path { path in
                for box in LinkCursor.codeBoxes(runs, size: size, width: proxy.size.width) {
                    path.addRoundedRect(in: box, cornerSize: CGSize(width: 3.5, height: 3.5))
                }
            }
            boxes.fill(theme.dim.opacity(0.10))
            boxes.stroke(theme.dim.opacity(0.35), lineWidth: 0.5)
        }
    }
}

extension View {
    /// Draws a box behind each run of inline code in this line of a message.
    @ViewBuilder
    func codeBoxes(_ runs: [Inline], size: CGFloat, theme: Theme) -> some View {
        if runs.contains(where: \.isCode) {
            background { CodeBoxes(runs: runs, size: size, theme: theme) }
        } else {
            self
        }
    }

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
