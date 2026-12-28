import AppKit
import SwiftUI

/// Fonts, colours and indents for what `RichFormat` and `RichBlock` say, close
/// to what the message will look like once it is sent.
@MainActor
struct RichStyle {
    let theme: Theme

    /// Where a paragraph's own words start.
    static func indent(_ block: RichBlock) -> CGFloat {
        let left = CGFloat(block.quote) * BlockMetrics.card.width
        let nested = CGFloat(block.level) * BlockMetrics.nested
        switch block.kind {
        case .text, .heading: return left
        case .bullet: return left + nested + BlockMetrics.dot + BlockMetrics.dotGap
        case .numbered: return left + nested + BlockMetrics.number + BlockMetrics.numberGap
        case .code: return left + BlockMetrics.code.width
        }
    }

    func attributes(_ format: RichFormat, _ block: RichBlock) -> [NSAttributedString.Key: Any] {
        let tint = Tint(style: format.css)
        var size = tint.points(base: BlockMetrics.size)
        if case .heading(let level) = block.kind { size *= ([1: 20, 2: 18, 3: 16][level] ?? 14) / 14 }
        var heading = false
        if case .heading = block.kind { heading = true }

        var font = format.code || block.isCode
            ? NSFont.monospacedSystemFont(ofSize: Inline.codeSize, weight: format.bold ? .semibold : .regular)
            : NSFont.systemFont(ofSize: size, weight: format.bold || heading ? .semibold : .regular)
        if format.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }

        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = Self.indent(block)
        paragraph.headIndent = Self.indent(block)
        // Kept clear of the right side of the boxes around it.
        paragraph.tailIndent = -CGFloat(block.quote) * BlockMetrics.card.width
            - (block.isCode ? BlockMetrics.code.width : 0)

        var color = NSColor(tint.color.flatMap(theme.legible) ?? theme.text)
        if format.link != nil { color = NSColor(theme.accent) }
        var all: [NSAttributedString.Key: Any] = [
            .richFormat: format, .richBlock: block,
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
        ]
        if format.underline || format.link != nil { all[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if format.strike { all[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return all
    }

    /// Draws every run of a range as its format and block say.
    func apply(to string: NSMutableAttributedString, in range: NSRange) {
        var at = range.location
        while at < NSMaxRange(range) {
            var formatted = NSRange(), blocked = NSRange()
            let rest = NSRange(location: at, length: NSMaxRange(range) - at)
            let format = string.attribute(
                .richFormat, at: at, longestEffectiveRange: &formatted, in: rest
            ) as? RichFormat ?? RichFormat()
            let block = string.attribute(
                .richBlock, at: at, longestEffectiveRange: &blocked, in: rest
            ) as? RichBlock ?? RichBlock()
            let run = NSIntersectionRange(formatted, blocked)
            var kept: [(NSRange, [NSAttributedString.Key: Any])] = []
            string.enumerateAttribute(.richRaw, in: run) { raw, range, _ in
                guard let raw else { return }
                let label = string.attribute(.richLabel, at: range.location, effectiveRange: nil) as? String ?? ""
                kept.append((range, [.richRaw: raw, .richLabel: label, .attachment: chip(label)]))
                if let picture = string.attribute(.richPicture, at: range.location, effectiveRange: nil) as? OutgoingPicture {
                    kept[kept.count - 1].1[.richPicture] = picture
                    kept[kept.count - 1].1[.attachment] = drawn(picture.image)
                } else if let raw = raw as? String, RichText.isPicture(raw), let image = Self.shown(raw) {
                    kept[kept.count - 1].1[.attachment] = drawn(image)
                }
            }
            string.setAttributes(attributes(format, block), range: run)
            for (range, attributes) in kept { string.addAttributes(attributes, range: range) }
            at = NSMaxRange(run)
        }
    }

    /// Small enough to leave room for the words around it.
    private static let picture = CGSize(width: 260, height: 130)

    /// An image of a sent message, if the row above has fetched it.
    private static func shown(_ raw: String) -> NSImage? {
        guard let picture = HTMLBlock.pictures(in: HTMLText.render(raw)).first,
              case .ready(let image) = Pictures.shared.slot(of: picture).state
        else { return nil }
        return image
    }

    private func drawn(_ image: NSImage) -> NSTextAttachment {
        let size = Zoom.fitted(image.size, in: Self.picture)
        let edge = NSColor(theme.rule)
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: size, flipped: false) { rect in
            let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            image.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
            edge.setStroke()
            shape.stroke()
            return true
        }
        attachment.bounds = NSRect(x: 0, y: -4, width: size.width, height: size.height)
        return attachment
    }

    /// Stands for something the box cannot edit, a table say.
    private func chip(_ label: String) -> NSTextAttachment {
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor(theme.dim),
        ])
        let fill = NSColor(theme.dim.opacity(0.18))
        let size = NSSize(width: ceil(text.size().width) + 14, height: 17)
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: size, flipped: false) { rect in
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
            text.draw(at: NSPoint(x: 7, y: 1.5))
            return true
        }
        attachment.bounds = NSRect(x: 0, y: -4, width: size.width, height: size.height)
        return attachment
    }
}

/// Lays the box out the way a row stacks its blocks: the same gaps, and the same
/// padding inside a card or a box of code.
///
/// Paragraph spacing cannot do it. AppKit drops the space above a first line,
/// and the padding depends on the neighbours and not on the paragraph.
final class RichLayout: NSLayoutManager, NSLayoutManagerDelegate {
    /// See `RichText.tail`.
    var tail = RichBlock()

    /// The room above and below a paragraph, for what opens and closes there.
    /// Nil stands for either end of the message.
    static func room(_ block: RichBlock, after: RichBlock?, before: RichBlock?) -> (top: CGFloat, bottom: CGFloat) {
        func edge(_ other: RichBlock?) -> CGFloat {
            CGFloat(max(block.quote - (other?.quote ?? 0), 0)) * BlockMetrics.card.height
                + (block.isCode && other != block ? BlockMetrics.code.height : 0)
        }
        let gap = before == nil ? 0 : block.isCode && before == block ? BlockMetrics.leading : BlockMetrics.gap
        return (edge(after), edge(before) + gap)
    }

    private func block(_ text: NSTextStorage, _ location: Int) -> RichBlock? {
        if location == text.length { return text.length == 0 || text.string.hasSuffix("\n") ? tail : nil }
        return location < 0 ? nil : RichText.block(in: text, at: location) ?? RichBlock()
    }

    func layoutManager(
        _ layout: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
        in container: NSTextContainer, forGlyphRange glyphs: NSRange
    ) -> Bool {
        guard let text = textStorage else { return false }
        let line = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let whole = (text.string as NSString).paragraphRange(for: line)
        guard let own = block(text, whole.location) else { return false }
        let room = Self.room(own, after: block(text, whole.location - 1), before: block(text, NSMaxRange(whole)))
        // SwiftUI rounds each half of a line up, which only shows at heading sizes.
        if case .heading = own.kind, let font = text.attribute(.font, at: line.location, effectiveRange: nil) as? NSFont {
            let height = max(font.ascender.rounded(.up) - font.descender.rounded(.down), rect.pointee.height)
            rect.pointee.size.height = height
            used.pointee.size.height = height
        }
        // The code font is shorter, so code alone on a line would jump down a
        // point as soon as a word is typed beside it.
        let short = BlockMetrics.line - rect.pointee.height
        if short > 0, !own.isCode, holdsCode(text, line) {
            rect.pointee.size.height += short
            used.pointee.size.height += short
            baselineOffset.pointee += short
        }
        let top = line.location == whole.location ? room.top : 0
        let bottom = NSMaxRange(line) == NSMaxRange(whole) ? room.bottom : BlockMetrics.leading
        rect.pointee.size.height += top + bottom
        used.pointee.origin.y += top
        baselineOffset.pointee += top
        return true
    }

    private func holdsCode(_ text: NSTextStorage, _ range: NSRange) -> Bool {
        var found = false
        text.enumerateAttribute(.richFormat, in: range) { value, _, stop in
            guard (value as? RichFormat)?.code == true else { return }
            found = true
            stop.pointee = true
        }
        return found
    }

    /// The empty last line, which the delegate is never asked about.
    override func setExtraLineFragmentRect(_ rect: NSRect, usedRect: NSRect, textContainer: NSTextContainer) {
        guard let text = textStorage else { return }
        let room = Self.room(tail, after: block(text, text.length - 1), before: nil)
        super.setExtraLineFragmentRect(
            NSRect(x: rect.minX, y: rect.minY + room.top, width: rect.width, height: rect.height),
            usedRect: usedRect.offsetBy(dx: 0, dy: room.top), textContainer: textContainer
        )
    }

    /// The padding above the first line and under the last one counts, or the box
    /// would cut it off.
    override func usedRect(for container: NSTextContainer) -> NSRect {
        var used = super.usedRect(for: container)
        used.size.height = used.maxY
        used.origin.y = 0
        if extraLineFragmentTextContainer != nil {
            used.size.height = extraLineFragmentRect.maxY
                + Self.room(tail, after: nil, before: nil).bottom
        } else if numberOfGlyphs > 0 {
            let last = lineFragmentRect(forGlyphAt: numberOfGlyphs - 1, effectiveRange: nil)
            used.size.height = max(used.height, last.maxY)
        }
        return used
    }
}

/// What the buttons above the box light up for. An object of its own, so the
/// caret moving redraws the buttons and not the composer.
@MainActor
final class RichState: ObservableObject {
    @Published var format = RichFormat()
    @Published var block = RichBlock()
    /// The address being typed for a link, or nil when nobody is making one.
    @Published var linking: String?
    /// Where the words of that link are, from the top left of what the box shows.
    fileprivate(set) var linkPlace = CGRect.zero

    fileprivate func set(_ format: RichFormat, _ block: RichBlock) {
        if self.format != format { self.format = format }
        if self.block != block { self.block = block }
    }
}

/// The message box: a text view that knows bold, lists, quotes and code.
///
/// Text carries `RichFormat` and `RichBlock`, and every font and indent is
/// worked out from them. List markers are drawn, never typed, so nothing has to
/// tell a marker from a word on the way out.
final class RichTextView: NSTextView {
    /// ⌘Return, which sends from anywhere.
    var submit: (() -> Void)?
    /// Off for an edit, which cannot add an image or a file.
    var takesFiles = false
    /// Handed the files that are not images: they go beside the words.
    var attach: (([URL]) -> Void)?
    /// The images last copied from here. HTML only carries their names.
    private var copied: [OutgoingPicture] = []
    /// Counts the messages the box has held, so an image that was slow to read
    /// does not land in the next one.
    private var loads = 0
    /// Another one in the tests, which must not touch your clipboard.
    var clipboard = NSPasteboard.general
    private var style = RichStyle(theme: .dark)
    private let state: RichState
    private var format = RichFormat()
    private var tail: RichBlock {
        get { layout.tail }
        set { layout.tail = newValue }
    }
    /// The link being made, while the caret is in the address field.
    private var linked: NSRange?

    /// A copy inside the app keeps the formatting. Text from anywhere else is
    /// pasted plain, without the fonts and colours of the page it came from.
    private static let html = NSPasteboard.PasteboardType("com.kernoeb.squadsmac.html")

    /// Held here: a text view made by hand does not retain its storage.
    private let storage = NSTextStorage()
    private let layout = RichLayout()
    private var text: NSString { string as NSString }

    /// TextKit 1, because the boxes and the markers come from its line fragments.
    init(state: RichState) {
        self.state = state
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        // The container adds its own gap, which would put the text and the
        // placeholder on different columns.
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.delegate = layout
        super.init(frame: .zero, textContainer: container)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code only") }

    // MARK: Contents

    var content: RichText { RichText(NSAttributedString(attributedString: storage), tail: tail) }

    /// Replaces everything, with the caret at the end and nothing to undo:
    /// what was typed before belongs to another message.
    func load(_ content: RichText) {
        let next = NSMutableAttributedString(attributedString: content.string)
        style.apply(to: next, in: NSRange(location: 0, length: next.length))
        storage.setAttributedString(next)
        loads += 1
        tail = content.tail
        // An address still being typed was for the text that is gone.
        linked = nil
        if state.linking != nil { state.linking = nil }
        relayout()
        undoManager?.removeAllActions()
        setSelectedRange(NSRange(location: next.length, length: 0))
        follow()
        needsDisplay = true
    }

    /// The box is for another chat now. Two empty drafts look the same, so
    /// nothing is loaded to say so.
    func moveOn() { loads += 1 }

    func restyle(_ theme: Theme) {
        guard style.theme != theme || typingAttributes[.richFormat] == nil else { return }
        style = RichStyle(theme: theme)
        insertionPointColor = NSColor(theme.accent)
        style.apply(to: storage, in: NSRange(location: 0, length: storage.length))
        follow()
    }

    // MARK: Where the caret is

    /// The paragraph at a place, its line break included.
    private func paragraph(at location: Int) -> NSRange {
        text.paragraphRange(for: NSRange(location: min(location, text.length), length: 0))
    }

    private func block(at location: Int) -> RichBlock {
        RichText.block(in: storage, at: paragraph(at: location).location) ?? tail
    }

    private func format(at location: Int) -> RichFormat {
        guard storage.length > 0 else { return RichFormat() }
        let line = paragraph(at: location)
        let before = location > line.location
        guard before || line.length > 0 else { return RichFormat() }
        let place = before ? location - 1 : location
        var found = storage.attribute(.richFormat, at: place, effectiveRange: nil) as? RichFormat ?? RichFormat()
        // Typing after a link does not make it longer. Typing inside it does.
        if found.link != nil {
            let next = location < storage.length
                ? storage.attribute(.richFormat, at: location, effectiveRange: nil) as? RichFormat : nil
            if !before || next?.link != found.link { found.link = nil }
        }
        return found
    }

    /// Takes the style of wherever the selection now is.
    func follow() {
        let selected = selectedRange()
        format = selected.length > 0
            ? storage.attribute(.richFormat, at: selected.location, effectiveRange: nil) as? RichFormat ?? RichFormat()
            : format(at: selected.location)
        type(format)
    }

    private func type(_ next: RichFormat) {
        format = next
        let block = block(at: selectedRange().location)
        typingAttributes = style.attributes(next, block)
        state.set(next, block)
    }

    // MARK: Keeping paragraphs whole

    /// Joining two lines, or pasting into one, leaves a paragraph that is two
    /// things at once. Its first character says which one it is.
    override func didChangeText() {
        // Not while an accent is being composed: that text is not ours yet.
        if !hasMarkedText() {
            var at = 0
            storage.beginEditing()
            while at < storage.length {
                let line = paragraph(at: at)
                let block = RichText.block(in: storage, at: at) ?? tail
                var whole = NSRange()
                let same = storage.attribute(
                    .richBlock, at: at, longestEffectiveRange: &whole, in: line
                ) != nil && whole == line
                if !same {
                    storage.addAttribute(.richBlock, value: block, range: line)
                    style.apply(to: storage, in: line)
                }
                at = NSMaxRange(line)
                // Emptying the last line does not change what it is.
                if at == storage.length, !text.hasSuffix("\n") { tail = block }
            }
            storage.endEditing()
            relayout()
        }
        needsDisplay = true
        super.didChangeText()
    }

    /// A line's padding depends on the lines around it, and AppKit only lays out
    /// again the one that changed.
    private func relayout() {
        let all = NSRange(location: 0, length: storage.length)
        // Room for the box around code, taken the way a row takes it.
        storage.beginEditing()
        storage.removeAttribute(.kern, range: all)
        for run in codeRuns() {
            storage.addAttribute(.kern, value: Inline.codePadding, range: NSRange(location: NSMaxRange(run) - 1, length: 1))
            if run.location > paragraph(at: run.location).location {
                storage.addAttribute(.kern, value: Inline.codePadding, range: NSRange(location: run.location - 1, length: 1))
            }
        }
        storage.endEditing()
        layout.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
        needsDisplay = true
    }

    private func codeRuns() -> [NSRange] {
        var runs: [NSRange] = []
        storage.enumerateAttribute(.richFormat, in: NSRange(location: 0, length: storage.length)) { value, run, _ in
            guard (value as? RichFormat)?.code == true else { return }
            for line in RichText.paragraphs(of: storage) {
                let part = NSIntersectionRange(line, run)
                guard part.length > 0 else { continue }
                // Half of it bold is still one box.
                if let last = runs.last, NSMaxRange(last) == part.location {
                    runs[runs.count - 1].length += part.length
                } else {
                    runs.append(part)
                }
            }
        }
        return runs
    }

    // MARK: Commands

    func toggle(_ style: WritableKeyPath<RichFormat, Bool>) {
        let selected = selectedRange()
        guard !block(at: selected.location).isCode else { return }
        guard selected.length > 0 else {
            var next = format
            next[keyPath: style].toggle()
            type(next)
            return
        }
        var all = true
        storage.enumerateAttribute(.richFormat, in: selected) { value, _, _ in
            if (value as? RichFormat)?[keyPath: style] != true { all = false }
        }
        reformat(selected) { $0[keyPath: style] = !all }
    }

    private func reformat(_ range: NSRange, _ change: (inout RichFormat) -> Void) {
        edit(range) {
            storage.enumerateAttribute(.richFormat, in: range) { value, run, _ in
                var next = value as? RichFormat ?? RichFormat()
                change(&next)
                storage.addAttribute(.richFormat, value: next, range: run)
            }
        }
    }

    /// Changes how a range is drawn, in one step of undo.
    private func edit(_ range: NSRange, _ change: () -> Void) {
        guard shouldChangeText(in: range, replacementString: nil) else { return }
        storage.beginEditing()
        change()
        style.apply(to: storage, in: range)
        storage.endEditing()
        didChangeText()
        follow()
    }

    /// Turns the selected lines into this, or back to plain text when they
    /// already are.
    func toggle(_ kind: RichBlock.Kind) {
        let now = block(at: selectedRange().location)
        let same: Bool
        switch (now.kind, kind) {
        case (.bullet, .bullet), (.numbered, .numbered), (.code, .code): same = true
        default: same = false
        }
        reblock {
            $0.kind = same ? .text : kind
            if !$0.isList { $0.level = 0 }
        }
    }

    func toggleQuote() {
        let quoted = block(at: selectedRange().location).quote > 0
        reblock { $0.quote = quoted ? 0 : 1 }
    }

    /// Deeper or shallower. False when the caret is not in a list, which leaves
    /// Tab to do what it always does.
    func indent(_ by: Int) -> Bool {
        let line = paragraph(at: selectedRange().location)
        let now = block(at: line.location)
        guard now.isList else { return false }
        let above = line.location > 0 ? block(at: line.location - 1) : RichBlock()
        let deepest = above.isList ? above.level + 1 : 0
        reblock { $0.level = min(max($0.level + by, 0), max(deepest, 0)) }
        return true
    }

    private func reblock(_ change: (inout RichBlock) -> Void) {
        let selected = selectedRange()
        let lines = text.paragraphRange(for: selected)
        // The empty last line has no character to carry it.
        if NSMaxRange(lines) == text.length, lines.length == 0 || text.hasSuffix("\n"),
           NSMaxRange(selected) == text.length {
            change(&tail)
        }
        guard lines.length > 0 else {
            follow()
            relayout()
            delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: self))
            return
        }
        edit(lines) {
            var at = lines.location
            while at < NSMaxRange(lines) {
                let line = paragraph(at: at)
                at = NSMaxRange(line)
                var next = block(at: line.location)
                change(&next)
                // Code only sends characters, which would lose a table.
                if next.isCode, holdsRaw(line) { continue }
                storage.addAttribute(.richBlock, value: next, range: line)
                // Code is code all through: bold in it would not be sent.
                if next.isCode { storage.addAttribute(.richFormat, value: RichFormat(), range: line) }
            }
        }
    }

    private func holdsRaw(_ range: NSRange) -> Bool {
        var found = false
        storage.enumerateAttribute(.richRaw, in: range) { raw, _, stop in
            guard raw != nil else { return }
            found = true
            stop.pointee = true
        }
        return found
    }

    /// Return in a list or a box of code, where the message is not finished yet.
    /// False anywhere else, where Return sends.
    func continueBlock() -> Bool {
        let now = block(at: selectedRange().location)
        guard now.isList || now.isCode else { return false }
        breakLine()
        return true
    }

    /// Shift-Return: the next item of a list, or out of it from an empty one.
    func breakLine() {
        let line = paragraph(at: selectedRange().location)
        let now = block(at: line.location)
        let empty = text.substring(with: line).trimmingCharacters(in: .newlines).isEmpty
        // A blank line with more of the same code under it is part of the code.
        let inside = now.isCode && NSMaxRange(line) > line.location && block(at: NSMaxRange(line)) == now
        if empty, selectedRange().length == 0, now != RichBlock(), !inside {
            leave(now)
            return
        }
        let carried = format
        // The line break belongs to the line it ends, and so does a new last line.
        let last = NSMaxRange(selectedRange()) == text.length
        var next = now
        if case .heading = now.kind { next.kind = .text }
        super.insertText("\n", replacementRange: selectedRange())
        if last {
            tail = next
            relayout()
        }
        type(now.isCode ? RichFormat() : carried)
        needsDisplay = true
    }

    /// One step out: a nested item first, then the list, then the quote.
    private func leave(_ now: RichBlock) {
        reblock {
            if $0.isList, $0.level > 0 {
                $0.level -= 1
            } else if $0.kind != .text {
                $0.kind = .text
                $0.level = 0
            } else {
                $0.quote = 0
            }
        }
    }

    /// At the start of a list item, Backspace takes the marker away first.
    override func deleteBackward(_ sender: Any?) {
        let selected = selectedRange()
        let line = paragraph(at: selected.location)
        let now = block(at: line.location)
        // Inside a box of code it joins two lines, as in any text.
        let inside = now.isCode && line.location > 0 && block(at: line.location - 1) == now
        guard selected.length == 0, selected.location == line.location, now != RichBlock(),
              !inside, !hasMarkedText()
        else {
            super.deleteBackward(sender)
            return
        }
        leave(now)
    }

    /// At the end of code, the right arrow steps out of it: there may be nothing
    /// after it to move to.
    override func moveRight(_ sender: Any?) {
        let selected = selectedRange()
        guard selected.length == 0, !hasMarkedText() else { return super.moveRight(sender) }
        if format.code, !codeFollows(selected.location) {
            var next = format
            next.code = false
            type(next)
        } else if selected.location == text.length, block(at: selected.location).isCode {
            leaveCode()
        } else {
            super.moveRight(sender)
        }
    }

    /// The down arrow leaves a box of code from its last line, when it ends the message.
    override func moveDown(_ sender: Any?) {
        let selected = selectedRange()
        guard selected.length == 0, !hasMarkedText(), block(at: selected.location).isCode,
              onLastLine(selected.location)
        else { return super.moveDown(sender) }
        leaveCode()
    }

    /// Whether the code at the caret goes on after it, on the same line.
    private func codeFollows(_ location: Int) -> Bool {
        guard location < storage.length, text.character(at: location) != 10 else { return false }
        return (storage.attribute(.richFormat, at: location, effectiveRange: nil) as? RichFormat)?.code == true
    }

    private func onLastLine(_ location: Int) -> Bool {
        guard location < text.length else { return true }
        guard !text.hasSuffix("\n"), let container = textContainer else { return false }
        layout.ensureLayout(for: container)
        let here = layout.lineFragmentRect(
            forGlyphAt: layout.glyphIndexForCharacter(at: location), effectiveRange: nil
        )
        return here == layout.lineFragmentRect(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil)
    }

    /// Onto a plain line under the code that ends the message.
    private func leaveCode() {
        setSelectedRange(NSRange(location: text.length, length: 0))
        var next = block(at: text.length)
        next.kind = .text
        // On an empty last line there is already a line to stand on.
        if text.length > 0, !text.hasSuffix("\n") {
            super.insertText("\n", replacementRange: selectedRange())
        }
        tail = next
        relayout()
        type(RichFormat())
        delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: self))
    }

    // MARK: Links

    /// Opens the address field for the selection, or for the link at the caret.
    func startLink() {
        var range = selectedRange()
        guard !block(at: range.location).isCode else { return }
        var href: String?
        if storage.length > 0 {
            let place = min(range.location, storage.length - 1)
            var whole = NSRange()
            // The address and not the whole format: a link can be half bold.
            href = (storage.attribute(.richFormat, at: place, effectiveRange: &whole) as? RichFormat)?.link
            if let href, range.length == 0 {
                range = whole
                var runs: [NSRange] = []
                storage.enumerateAttribute(.richFormat, in: paragraph(at: place)) { value, run, _ in
                    if (value as? RichFormat)?.link == href { runs.append(run) }
                }
                // Both ways, so each run found reaches the next one.
                for run in runs + runs.reversed()
                where run.location <= NSMaxRange(range) && NSMaxRange(run) >= range.location {
                    range = NSUnionRange(range, run)
                }
            }
        }
        linked = range
        state.linkPlace = place(of: range)
        state.linking = href?.replacingOccurrences(of: "&amp;", with: "&") ?? ""
    }

    private func place(of range: NSRange) -> CGRect {
        guard let container = textContainer else { return .zero }
        layout.ensureLayout(for: container)
        var rect = CGRect(x: 0, y: 0, width: 1, height: BlockMetrics.line)
        if range.length > 0 {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        } else if range.location == text.length, layout.extraLineFragmentTextContainer != nil {
            rect.origin = layout.extraLineFragmentRect.origin
        } else if storage.length > 0 {
            // The caret, right of the character before it or left of the one after.
            let after = range.location == text.length
            let glyph = layout.glyphIndexForCharacter(at: after ? range.location - 1 : range.location)
            let near = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            rect = CGRect(x: after ? near.maxX : near.minX, y: near.minY, width: 1, height: near.height)
        }
        let shown = visibleRect
        return rect.offsetBy(dx: textContainerOrigin.x - shown.minX, dy: textContainerOrigin.y - shown.minY)
            .intersection(CGRect(origin: .zero, size: shown.size).insetBy(dx: -1, dy: -1))
    }

    /// Puts the address on the text it was asked for. An empty one removes it.
    func finishLink(_ typed: String) {
        defer { cancelLink() }
        guard let range = linked, NSMaxRange(range) <= storage.length else { return }
        let address = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            if range.length > 0 { reformat(range) { $0.link = nil } }
            return
        }
        guard let url = Self.address(address) else { return }
        let href = HTMLText.escape(url)
        if range.length > 0 {
            reformat(range) { $0.link = href }
        } else {
            var link = format
            link.link = href
            insert(NSAttributedString(string: address, attributes: [.richFormat: link]), at: range)
        }
    }

    func cancelLink() {
        linked = nil
        if state.linking != nil { state.linking = nil }
        window?.makeFirstResponder(self)
    }

    /// "example.com" as people type it. Nil for a scheme no message may carry.
    static func address(_ typed: String) -> String? {
        let named = typed.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:(?![0-9])", options: .regularExpression) != nil
        let whole = named ? typed : typed.contains("@") && !typed.contains("/") ? "mailto:" + typed : "https://" + typed
        return Inline.link(typed, whole).destination?.absoluteString
    }

    // MARK: Typing

    private func insert(_ piece: NSAttributedString, at range: NSRange) {
        guard shouldChangeText(in: range, replacementString: piece.string) else { return }
        let next = NSMutableAttributedString(attributedString: piece)
        let block = block(at: range.location)
        next.enumerateAttribute(.richBlock, in: NSRange(location: 0, length: next.length)) { value, run, _ in
            if value == nil { next.addAttribute(.richBlock, value: block, range: run) }
        }
        style.apply(to: next, in: NSRange(location: 0, length: next.length))
        storage.replaceCharacters(in: range, with: next)
        setSelectedRange(NSRange(location: range.location + next.length, length: 0))
        didChangeText()
        follow()
    }

    /// AppKit gives the next character the style of the one just deleted. The
    /// buttons say what it will be, so it has to be that.
    private func claimStyle() {
        typingAttributes = style.attributes(format, block(at: selectedRange().location))
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if !hasMarkedText() { claimStyle() }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        if !hasMarkedText() { claimStyle() }
        super.insertText(string, replacementRange: replacementRange)
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        guard typed.count == 1, !hasMarkedText(), selectedRange().length == 0 else { return }
        shorthand(typed)
    }

    /// What people type for a list, a quote or code, as Teams reads it. One
    /// step of undo gives back the characters.
    private func shorthand(_ typed: String) {
        let caret = selectedRange().location
        let line = paragraph(at: caret)
        let block = block(at: line.location)
        guard !block.isCode, !format.code else { return }
        let before = text.substring(with: NSRange(location: line.location, length: caret - line.location))
        let opening = NSRange(location: line.location, length: caret - line.location)

        if block.kind == .text {
            var kind: RichBlock.Kind?
            if before == "- " || before == "* " { kind = .bullet }
            if before == "```" { kind = .newCode }
            if let marks = before.wholeMatch(of: #/(#{1,3}) /#)?.1 { kind = .heading(marks.count) }
            if let digits = before.wholeMatch(of: #/([0-9]{1,3})[.)] /#)?.1 { kind = .numbered(Int(digits) ?? 1) }
            if let kind {
                splitUndo()
                insert(NSAttributedString(), at: opening)
                reblock { $0.kind = kind }
                return
            }
            if before == "> ", block.quote == 0 {
                splitUndo()
                insert(NSAttributedString(), at: opening)
                reblock { $0.quote = 1 }
                return
            }
        }
        if typed == "`" { wrap(before, #/(`[^`]+`)$/#, caret, \.code) }
        // One mark, as in Teams, only where a word starts: `2*3*4` and
        // `snake_case_name` are left alone.
        if typed == "*" { wrap(before, #/(?:^|[\s(\["'«_~])(\*[^*\s](?:[^*]*[^*\s])?\*)$/#, caret, \.bold) }
        if typed == "~" { wrap(before, #/(?:^|[\s(\["'«*_])(~[^~\s](?:[^~]*[^~\s])?~)$/#, caret, \.strike) }
        if typed == ")" { link(before, caret) }
        if typed == "_" { wrap(before, #/(?:^|[\s(\["'«*~])(_[^_\s](?:[^_]*[^_\s])?_)$/#, caret, \.italic) }
    }

    /// `[words](address)`, left as typed when the address is not one.
    private func link(_ before: String, _ caret: Int) {
        guard let match = before.firstMatch(of: #/\[([^\[\]]+)\]\(([^()\s]+)\)$/#),
              let url = Self.address(String(match.2))
        else { return }
        let length = (String(match.0) as NSString).length
        let whole = NSRange(location: caret - length, length: length)
        let words = NSRange(location: whole.location + 1, length: (String(match.1) as NSString).length)
        let piece = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: words))
        piece.enumerateAttribute(.richFormat, in: NSRange(location: 0, length: piece.length)) { value, run, _ in
            var next = value as? RichFormat ?? RichFormat()
            next.link = HTMLText.escape(url)
            piece.addAttribute(.richFormat, value: next, range: run)
        }
        let after = format
        splitUndo()
        insert(piece, at: whole)
        type(after)
    }

    /// Undo groups everything one key press did. Ending the group here makes the
    /// characters typed one step, and what they turned into another.
    private func splitUndo() {
        breakUndoCoalescing()
        if let undoManager, undoManager.groupsByEvent, undoManager.groupingLevel == 1 {
            undoManager.endUndoGrouping()
            // The end of the event closes this one.
            undoManager.beginUndoGrouping()
        }
    }

    private func wrap(
        _ before: String, _ pattern: Regex<(Substring, Substring)>, _ caret: Int,
        _ style: WritableKeyPath<RichFormat, Bool>
    ) {
        guard let match = before.firstMatch(of: pattern) else { return }
        let length = (String(match.1) as NSString).length
        let whole = NSRange(location: caret - length, length: length)
        let inner = NSRange(location: whole.location + 1, length: length - 2)
        let piece = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: inner))
        piece.enumerateAttribute(.richFormat, in: NSRange(location: 0, length: piece.length)) { value, run, _ in
            var next = value as? RichFormat ?? RichFormat()
            next[keyPath: style] = true
            piece.addAttribute(.richFormat, value: next, range: run)
        }
        var after = format
        after[keyPath: style] = false
        splitUndo()
        insert(piece, at: whole)
        type(after)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let held = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (held, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "b"): toggle(\.bold)
        case (.command, "i"): toggle(\.italic)
        case (.command, "u"): toggle(\.underline)
        case (.command, "e"): toggle(\.code)
        case ([.command, .shift], "x"): toggle(\.strike)
        case (.command, "k"): startLink()
        case (.command, "\r"): submit?()
        // Before the menu, which may not think an image can be pasted.
        case (.command, "v") where wantsFiles(of: clipboard): paste(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func handleTextCheckingResults(
        _ results: [NSTextCheckingResult], forRange range: NSRange, types: NSTextCheckingTypes,
        options: [NSSpellChecker.OptionKey: Any] = [:], orthography: NSOrthography, wordCount: Int
    ) {
        super.handleTextCheckingResults(
            outsideCode(results, from: range.location), forRange: range, types: types,
            options: options, orthography: orthography, wordCount: wordCount
        )
    }

    /// Smart quotes and dashes are for prose: code stays as it was typed. AppKit
    /// counts each result from the start of the range it checked.
    func outsideCode(_ results: [NSTextCheckingResult], from start: Int) -> [NSTextCheckingResult] {
        results.filter { result in
            let place = start + result.range.location
            guard result.replacementString != nil, place < storage.length else { return true }
            let format = storage.attribute(.richFormat, at: place, effectiveRange: nil) as? RichFormat
            return format?.code != true && !block(at: place).isCode
        }
    }

    // MARK: Copy and paste

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.html, .html, .string] }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.html, .string] }

    private func takeFiles(from board: NSPasteboard) -> Bool {
        guard takesFiles else { return false }
        let sources = OutgoingPicture.sources(on: board)
        guard !sources.isEmpty else { return false }
        Task { await add(sources) }
        return true
    }

    private func wantsFiles(of board: NSPasteboard) -> Bool {
        takesFiles && OutgoingPicture.isHeld(by: board)
    }

    /// How many more images fit. The selected ones are about to be replaced.
    private var room: Int {
        let going = RichText(storage.attributedSubstring(from: selectedRange())).pictures.count
        return max(OutgoingPicture.most - content.pictures.count + going, 0)
    }

    /// Puts images at the caret, as many as still fit, and hands on the rest.
    func add(_ sources: [OutgoingPicture.Source]) async {
        guard takesFiles, !sources.isEmpty else { return }
        let load = loads
        // A file can sit on a slow disk.
        let read = await Task.detached { sources.map { $0.load() } }.value
        guard load == loads else { return NSSound.beep() }
        var found: [OutgoingPicture] = []
        var files: [URL] = []
        for (source, data) in zip(sources, read) {
            if let picture = data.flatMap(OutgoingPicture.init(data:)) {
                found.append(picture)
            } else if case .file(let url) = source {
                files.append(url)
            }
        }
        if !files.isEmpty { attach?(files) }
        let room = room
        for picture in found.prefix(room) { insert(picture) }
        if found.count + files.count < sources.count || found.count > room { NSSound.beep() }
    }

    /// On a line of its own, with the caret under it. In a list it stays in its
    /// item. Code only sends characters, so there it goes after the box.
    private func insert(_ picture: OutgoingPicture) {
        var range = selectedRange()
        var now = block(at: range.location)
        if now.isCode {
            var end = NSMaxRange(paragraph(at: range.location))
            while end < text.length, block(at: end) == now { end = NSMaxRange(paragraph(at: end)) }
            if end == text.length {
                leaveCode()
                end = text.length
            }
            range = NSRange(location: end, length: 0)
            now = block(at: end)
        }
        let piece = NSMutableAttributedString(string: "\u{FFFC}", attributes: [
            .richRaw: picture.tag, .richLabel: "Image", .richPicture: picture, .richFormat: RichFormat(),
        ])
        guard !now.isList else { return insert(piece, at: range) }

        let plain = RichBlock(quote: now.quote)
        piece.append(NSAttributedString(string: "\n", attributes: [.richFormat: RichFormat()]))
        piece.addAttribute(.richBlock, value: plain, range: NSRange(location: 0, length: piece.length))
        if range.location > paragraph(at: range.location).location {
            piece.insert(NSAttributedString(string: "\n", attributes: [
                .richFormat: RichFormat(), .richBlock: now,
            ]), at: 0)
        }
        if NSMaxRange(range) == text.length { tail = plain }
        insert(piece, at: range)
        scrollRangeToVisible(selectedRange())
    }

    override func paste(_ sender: Any?) {
        if !takeFiles(from: clipboard) { super.paste(sender) }
    }

    /// The view reads no image itself, so Paste would be greyed out.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), wantsFiles(of: clipboard) { return true }
        return super.validateUserInterfaceItem(item)
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.fileURL, .png, .tiff]
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        wantsFiles(of: sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        wantsFiles(of: sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        wantsFiles(of: sender.draggingPasteboard) || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        takeFiles(from: sender.draggingPasteboard) || super.performDragOperation(sender)
    }

    override func writeSelection(to board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let picked = storage.attributedSubstring(from: selectedRange())
        // Dragging words comes here too, and must not forget a copied image.
        let images = RichText(picked).pictures
        if !images.isEmpty { copied = images }
        switch type {
        case .html:
            // The name of an image means nothing outside the box.
            let html = RichText(picked).html
                .replacingOccurrences(of: "<img src=\"cid:[^>]*>", with: "", options: .regularExpression)
            return board.setString(html, forType: type)
        case Self.html:
            // HTML drops the spaces at either end, so they go around it.
            let ends = Self.ends(of: picked.string)
            return board.setString(ends.before + RichText(picked).html + ends.after, forType: type)
        case .string:
            let words = picked.string.replacingOccurrences(of: "\u{FFFC}", with: "")
                .replacingOccurrences(of: "\u{2028}", with: "\n")
            return board.setString(words, forType: type)
        default: return false
        }
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard var source = board.string(forType: type) else { return false }
        let range = selectedRange()
        if type == Self.html {
            guard block(at: range.location).isCode else {
                insert(pasted(restored(Self.piece(source)), at: range), at: range)
                return true
            }
            // Code takes the words, not the HTML around them.
            source = board.string(forType: .string) ?? ""
        }
        let plain = source.replacingOccurrences(of: "\r\n", with: "\n")
        // An address pasted over words is the link they should carry. Over
        // another address, it takes its place.
        var pasted = format
        let picked = text.substring(with: range)
        if range.length > 0, !picked.contains("\n"),
           plain.range(of: "^https?://\\S+$", options: .regularExpression) != nil,
           !block(at: range.location).isCode {
            guard picked.range(of: "^\\s*(https?://|www\\.)\\S+\\s*$", options: .regularExpression) != nil else {
                reformat(range) { $0.link = HTMLText.escape(plain) }
                return true
            }
            pasted.link = nil
        }
        insert(NSAttributedString(string: plain, attributes: [.richFormat: pasted]), at: range)
        return true
    }

    /// The images a copy named, put back. One that is not at hand any more, that
    /// an edit cannot take or that is one too many is left out.
    private func restored(_ piece: NSAttributedString) -> NSAttributedString {
        let next = NSMutableAttributedString(attributedString: piece)
        var room = takesFiles ? room : 0
        var gone: [NSRange] = []
        next.enumerateAttribute(.richRaw, in: NSRange(location: 0, length: next.length)) { raw, run, _ in
            guard let raw = raw as? String, RichText.isPicture(raw) else { return }
            guard RichText.isOutgoing(raw) else {
                // One already sent can move inside its message, not into another.
                if takesFiles { gone.append(run) }
                return
            }
            guard room > 0, let old = copied.first(where: { $0.tag == raw }),
                  // Each its own, or two copies would be sent as one.
                  let picture = OutgoingPicture(data: old.data)
            else { return gone.append(run) }
            room -= 1
            next.addAttributes([.richPicture: picture, .richRaw: picture.tag], range: run)
        }
        for run in gone.reversed() { next.deleteCharacters(in: run) }
        return next
    }

    /// The white space at either end. All of it is before when there is nothing else.
    private static func ends(of text: String) -> (before: String, after: String) {
        let before = text.prefix(while: \.isWhitespace)
        let after = text.dropFirst(before.count).reversed().prefix(while: \.isWhitespace).reversed()
        return (String(before), String(after))
    }

    /// What `writeSelection` wrote, with the white space at its ends put back.
    private static func piece(_ source: String) -> NSAttributedString {
        let ends = ends(of: source)
        let piece = NSMutableAttributedString(attributedString: RichText(html: source).string)
        let inner = Self.ends(of: piece.string)
        let after = inner.after.utf16.count
        piece.deleteCharacters(in: NSRange(location: piece.length - after, length: after))
        piece.deleteCharacters(in: NSRange(location: 0, length: inner.before.utf16.count))

        // Each end belongs to the line it touches.
        func end(_ text: String, at location: Int) -> NSAttributedString {
            var all: [NSAttributedString.Key: Any] = [.richFormat: RichFormat()]
            if let block = RichText.block(in: piece, at: location) { all[.richBlock] = block }
            return NSAttributedString(string: text, attributes: all)
        }
        let before = end(ends.before, at: 0)
        piece.append(end(ends.after, at: max(piece.length - 1, 0)))
        piece.insert(before, at: 0)
        return piece
    }

    /// One line goes into the line it lands on, whatever it was before. Only an
    /// empty plain line takes what the piece was.
    private func pasted(_ piece: NSAttributedString, at range: NSRange) -> NSAttributedString {
        let line = paragraph(at: range.location)
        let ended = text.substring(with: line).hasSuffix("\n") ? 1 : 0
        let empty = range.location == line.location && NSMaxRange(range) >= NSMaxRange(line) - ended
        guard !piece.string.contains("\n"), !empty || block(at: range.location) != RichBlock()
        else { return piece }
        let next = NSMutableAttributedString(attributedString: piece)
        next.removeAttribute(.richBlock, range: NSRange(location: 0, length: next.length))
        return next
    }

    // MARK: Drawing

    /// A line or a finished box, on the way to the boxes around it.
    private struct Piece {
        var rect: NSRect
        let block: RichBlock
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let container = textContainer else { return }
        layout.ensureLayout(for: container)
        let origin = textContainerOrigin
        var pieces: [Piece] = []
        var baselines: [CGFloat] = []

        for line in RichText.paragraphs(of: storage) {
            let glyphs = layout.glyphRange(
                forCharacterRange: paragraph(at: line.location), actualCharacterRange: nil
            )
            guard glyphs.length > 0 else { continue }
            var area = NSRect.null
            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in area = area.union(used) }
            pieces.append(Piece(rect: area, block: block(at: line.location)))
            baselines.append(
                layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
                    + layout.location(forGlyphAt: glyphs.location).y
            )
        }
        if layout.extraLineFragmentTextContainer != nil {
            let used = layout.extraLineFragmentUsedRect
            let place = NSRect(x: used.minX, y: layout.extraLineFragmentRect.minY, width: 0, height: used.height)
            pieces.append(Piece(rect: place, block: tail))
            baselines.append(place.minY + NSFont.systemFont(ofSize: BlockMetrics.size).ascender)
        }

        let theme = style.theme
        let dim = theme.dim
        for box in cards(boxed(pieces)).reversed() {
            let code = box.block.isCode
            draw(
                box.rect.offsetBy(dx: origin.x, dy: origin.y), corner: BlockMetrics.corner,
                fill: code ? dim.opacity(0.10) : theme.rule.opacity(0.35),
                line: code ? dim.opacity(0.25) : theme.rule, width: 1, inside: true
            )
        }
        let mono = NSFont.monospacedSystemFont(ofSize: Inline.codeSize, weight: .regular)
        for run in codeRuns() {
            for box in LinkCursor.codeBoxes(run, font: mono, in: layout, container) {
                draw(
                    box.offsetBy(dx: origin.x, dy: origin.y), corner: 3.5,
                    fill: dim.opacity(0.10), line: dim.opacity(0.35), width: 0.5, inside: false
                )
            }
        }
        markers(pieces.map(\.block), baselines, origin)
    }

    private func draw(_ rect: NSRect, corner: CGFloat, fill: Color, line: Color, width: CGFloat, inside: Bool) {
        let shape = RoundedRectangle(cornerRadius: corner, style: inside ? .continuous : .circular)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.addPath(shape.path(in: rect).cgPath)
        context.setFillColor(NSColor(fill).cgColor)
        context.fillPath()
        let edge = inside ? shape.inset(by: width / 2).path(in: rect) : shape.path(in: rect)
        context.addPath(edge.cgPath)
        context.setStrokeColor(NSColor(line).cgColor)
        context.setLineWidth(width)
        context.strokePath()
    }

    /// Lines of the same code, as the one box around them.
    private func boxed(_ lines: [Piece]) -> [Piece] {
        var out: [Piece] = []
        for (at, line) in lines.enumerated() {
            guard line.block.isCode else {
                out.append(line)
                continue
            }
            let padding = BlockMetrics.code
            var rect = line.rect
            rect.size.width = rect.maxX - RichStyle.indent(line.block)
            rect.origin.x = RichStyle.indent(line.block)
            rect = rect.insetBy(dx: -padding.width, dy: -padding.height)
            if at > 0, lines[at - 1].block == line.block {
                out[out.count - 1].rect = out[out.count - 1].rect.union(rect)
            } else {
                out.append(Piece(rect: rect, block: line.block))
            }
        }
        return out
    }

    /// Every box to draw: the code, then the cards around it, innermost first.
    private func cards(_ pieces: [Piece]) -> [Piece] {
        var all = pieces.filter(\.block.isCode)
        var level = pieces
        for depth in stride(from: pieces.map(\.block.quote).max() ?? 0, to: 0, by: -1) {
            var next: [Piece] = []
            var open = false
            for piece in level {
                guard piece.block.quote >= depth else {
                    next.append(piece)
                    open = false
                    continue
                }
                let left = CGFloat(depth) * BlockMetrics.card.width
                let rect = NSRect(
                    x: left, y: piece.rect.minY, width: max(piece.rect.maxX - left, 0), height: piece.rect.height
                ).insetBy(dx: -BlockMetrics.card.width, dy: -BlockMetrics.card.height)
                if open {
                    next[next.count - 1].rect = next[next.count - 1].rect.union(rect)
                } else {
                    next.append(Piece(rect: rect, block: RichBlock(quote: depth)))
                }
                open = true
            }
            all += next.filter { $0.block == RichBlock(quote: depth) }
            level = next
        }
        return all
    }

    private func markers(_ blocks: [RichBlock], _ baselines: [CGFloat], _ origin: NSPoint) {
        var counts: [Int: (start: Int, next: Int)] = [:]
        for (block, baseline) in zip(blocks, baselines) {
            counts = block.isList ? counts.filter { $0.key <= block.level } : [:]
            let left = origin.x + CGFloat(block.quote) * BlockMetrics.card.width
                + CGFloat(block.level) * BlockMetrics.nested
            switch block.kind {
            case .text, .heading, .code: continue
            case .bullet:
                counts[block.level] = nil
                NSColor(style.theme.accent.opacity(0.55)).setFill()
                NSBezierPath(ovalIn: NSRect(
                    x: left, y: origin.y + baseline - BlockMetrics.dotLift - BlockMetrics.dot,
                    width: BlockMetrics.dot, height: BlockMetrics.dot
                )).fill()
            case .numbered(let start):
                let count = counts[block.level].flatMap { $0.start == start ? $0.next : nil } ?? start
                counts[block.level] = (start, count &+ 1)
                let font = NSFont.monospacedDigitSystemFont(ofSize: BlockMetrics.size, weight: .regular)
                let label = NSAttributedString(string: "\(count).", attributes: [
                    .font: font, .foregroundColor: NSColor(style.theme.dim),
                ])
                label.draw(at: NSPoint(
                    x: left + BlockMetrics.number - label.size().width, y: origin.y + baseline - font.ascender
                ))
            }
        }
    }
}
