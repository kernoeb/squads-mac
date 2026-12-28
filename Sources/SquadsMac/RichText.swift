import AppKit

/// How a run of text is styled. Kept apart from fonts and colours, which
/// `RichStyle` works out from it for the theme on screen.
struct RichFormat: Hashable {
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    var code = false
    /// The address as it stands in the HTML, entities and all.
    var link: String?
    /// Colours and sizes the box offers no button for, kept as they were.
    var css: String?
}

/// What a paragraph is. Every character of it carries the same one.
struct RichBlock: Hashable {
    enum Kind: Hashable {
        case text
        case bullet
        /// An item of the ordered list that starts at this number.
        case numbered(Int)
        case heading(Int)
        /// The attributes of its `<pre>`, and a number telling two boxes apart.
        case code(String, Int)

        /// A box of its own, told from every other by a number none of them has.
        static var newCode: Kind { .code("", Int.random(in: 1_000_000..<Int.max)) }
    }

    var kind = Kind.text
    /// How deep a list item sits, from zero.
    var level = 0
    /// How many quotes it is inside.
    var quote = 0

    var isList: Bool {
        switch kind {
        case .bullet, .numbered: return true
        case .text, .heading, .code: return false
        }
    }

    var isCode: Bool { if case .code = kind { return true } else { return false } }
}

extension NSAttributedString.Key {
    static let richFormat = NSAttributedString.Key("squads.format")
    static let richBlock = NSAttributedString.Key("squads.block")
    /// HTML the box cannot edit, a table say, on the one character that stands
    /// for it. It is sent back as it came.
    static let richRaw = NSAttributedString.Key("squads.raw")
    /// The image that character stands for, on its way out.
    static let richPicture = NSAttributedString.Key("squads.picture")
    /// What that character is drawn as.
    static let richLabel = NSAttributedString.Key("squads.label")
}

/// What the message box holds, and the HTML Teams stores for it.
///
/// One paragraph per line. A line break inside a list item is U+2028, which
/// AppKit lays out as a break without starting a new item.
struct RichText: Equatable {
    var string: NSAttributedString
    /// What the last line is when it is empty: it has no character to say.
    var tail = RichBlock()

    init(_ string: NSAttributedString = NSAttributedString(), tail: RichBlock = RichBlock()) {
        self.string = string
        self.tail = tail
    }

    init(plain: String) {
        string = NSAttributedString(
            string: plain.replacingOccurrences(of: "\r\n", with: "\n"),
            attributes: [.richFormat: RichFormat(), .richBlock: RichBlock()]
        )
    }

    /// The message as it can be edited. The reply quote is left out, because
    /// `chats edit` keeps it by itself.
    init(html: String) {
        var reader = RichReader(html)
        string = reader.read()
    }

    var plain: String { string.string }

    var isEmpty: Bool {
        plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasMoreThanPictures: Bool {
        let rest = NSMutableAttributedString(attributedString: string)
        var pictures: [NSRange] = []
        rest.enumerateAttribute(.richRaw, in: NSRange(location: 0, length: rest.length)) { value, run, _ in
            if let raw = value as? String, Self.isPicture(raw) { pictures.append(run) }
        }
        for run in pictures.reversed() { rest.deleteCharacters(in: run) }
        return !RichText(rest).isEmpty
    }

    /// The images in it, first to last.
    var pictures: [OutgoingPicture] {
        var found: [OutgoingPicture] = []
        string.enumerateAttribute(.richPicture, in: NSRange(location: 0, length: string.length)) { value, _, _ in
            if let picture = value as? OutgoingPicture { found.append(picture) }
        }
        return found
    }

    /// The images of a message already sent, as Teams stores them.
    var sentPictures: [String] {
        var found: [String] = []
        string.enumerateAttribute(.richRaw, in: NSRange(location: 0, length: string.length)) { value, _, _ in
            if let raw = value as? String, Self.isPicture(raw), !Self.isOutgoing(raw) { found.append(raw) }
        }
        return found
    }

    /// An emoji is an `<img>` too, but it belongs to the words.
    static func isPicture(_ raw: String) -> Bool {
        raw.lowercased().hasPrefix("<img") && !raw.contains("schema.skype.com/Emoji")
    }

    static func isOutgoing(_ raw: String) -> Bool { raw.hasPrefix("<img src=\"cid:") }

    /// Whether `chats edit` can rewrite a message: it needs words of its own,
    /// and the CLI refuses a clip because the edit would remove it.
    static func editable(_ html: String) -> Bool {
        html.range(of: "<(video|audio)\\b", options: [.regularExpression, .caseInsensitive]) == nil
            && RichText(html: html).hasMoreThanPictures
    }
}

// MARK: - To HTML

extension RichText {
    private struct Line {
        let range: NSRange
        let block: RichBlock
    }

    /// Empty when there is nothing to send.
    var html: String {
        guard !isEmpty else { return "" }
        var lines = Self.paragraphs(of: string).map { range in
            Line(range: range, block: Self.block(in: string, at: range.location) ?? tail)
        }
        while let first = lines.first, blank(first) { lines.removeFirst() }
        while let last = lines.last, blank(last) { lines.removeLast() }
        return write(lines[...], quote: 0)
    }

    /// The range of every line, without the line break that ends it.
    static func paragraphs(of string: NSAttributedString) -> [NSRange] {
        let text = string.string as NSString
        var ranges: [NSRange] = []
        var at = 0
        while at < text.length {
            let whole = text.paragraphRange(for: NSRange(location: at, length: 0))
            var end = NSMaxRange(whole)
            at = end
            while end > whole.location, [10, 13, 0x2029].contains(text.character(at: end - 1)) { end -= 1 }
            ranges.append(NSRange(location: whole.location, length: end - whole.location))
        }
        return ranges
    }

    static func block(in string: NSAttributedString, at location: Int) -> RichBlock? {
        guard location < string.length else { return nil }
        return string.attribute(.richBlock, at: location, effectiveRange: nil) as? RichBlock
    }

    private func blank(_ line: Line) -> Bool {
        (plain as NSString).substring(with: line.range)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func write(_ lines: ArraySlice<Line>, quote depth: Int) -> String {
        var out = ""
        var rest = lines
        while let first = rest.first {
            let run: ArraySlice<Line>
            if first.block.quote > depth {
                run = rest.prefix { $0.block.quote > depth }
                out += "<blockquote>" + write(run, quote: depth + 1) + "</blockquote>"
            } else {
                switch first.block.kind {
                case .bullet, .numbered:
                    run = rest.prefix { $0.block.isList && $0.block.quote == depth }
                    out += list(run)
                case .code(let attributes, _):
                    run = rest.prefix { $0.block == first.block }
                    let source = run.map { (plain as NSString).substring(with: $0.range) }
                    out += "<pre\(attributes)><code>"
                        + source.map(HTMLText.escape).joined(separator: "<br>")
                            .replacingOccurrences(of: "\u{2028}", with: "<br>") + "</code></pre>"
                case .heading(let size):
                    run = rest.prefix(1)
                    out += "<h\(size)>\(words(first))</h\(size)>"
                case .text:
                    if let raw = raw(first) {
                        run = rest.prefix(1)
                        out += raw
                    } else {
                        // One paragraph, so the blank lines between are kept.
                        run = rest.prefix {
                            $0.block.kind == .text && $0.block.quote == depth && raw($0) == nil
                        }
                        let lines = run.map(words)
                        out += "<p>" + lines.joined(separator: "<br />")
                        // A break that ends a paragraph draws nothing by itself.
                        if lines.last?.allSatisfy({ $0 == " " }) == true { out += "<br />" }
                        out += "</p>"
                    }
                }
            }
            rest = rest.dropFirst(run.count)
        }
        return out
    }

    /// One list and the lists inside it, each nested in the item above it.
    private func list(_ items: ArraySlice<Line>) -> String {
        guard let first = items.first else { return "" }
        let level = items.map(\.block.level).min() ?? 0
        let run = items.prefix { $0.block.level > level || $0.block.kind == first.block.kind }
        var open = "<ul>", close = "</ul>"
        if case .numbered(let start) = first.block.kind, first.block.level == level {
            open = start == 1 ? "<ol>" : "<ol start=\"\(start)\">"
            close = "</ol>"
        }
        var out = open
        var rest = run
        while let item = rest.first {
            let own = item.block.level == level
            if own { rest = rest.dropFirst() }
            let inner = rest.prefix { $0.block.level > level }
            rest = rest.dropFirst(inner.count)
            out += "<li>" + (own ? words(item) : "") + list(inner) + "</li>"
        }
        return out + close + list(items.dropFirst(run.count))
    }

    /// The HTML of a line that is a table, a rule or an image and nothing else.
    private func raw(_ line: Line) -> String? {
        guard line.range.length == 1,
              let raw = string.attribute(.richRaw, at: line.range.location, effectiveRange: nil) as? String,
              let raw = Self.alone(raw)
        else { return nil }
        return raw
    }

    /// An emoji by itself is still words. An image is a paragraph of its own.
    private static func alone(_ raw: String) -> String? {
        if isPicture(raw) { return "<p>\(raw)</p>" }
        return raw.hasPrefix("<img") ? nil : raw
    }

    private func words(_ line: Line) -> String {
        var out = ""
        let text = plain as NSString
        var at = line.range.location
        while at < NSMaxRange(line.range) {
            var run = NSRange()
            if let raw = string.attribute(.richRaw, at: at, effectiveRange: nil) as? String,
               text.character(at: at) == 0xFFFC {
                out += raw
                at += 1
                continue
            }
            let format = string.attribute(
                .richFormat, at: at, longestEffectiveRange: &run,
                in: NSRange(location: at, length: NSMaxRange(line.range) - at)
            ) as? RichFormat ?? RichFormat()
            let marker = text.range(of: "\u{FFFC}", range: run)
            if marker.location != NSNotFound { run.length = marker.location - at }
            // A stray marker with nothing behind it says nothing.
            guard run.length > 0 else { at += 1; continue }
            out += Self.wrapped(text.substring(with: run), format)
            at = NSMaxRange(run)
        }
        return out
    }

    private static func wrapped(_ text: String, _ format: RichFormat) -> String {
        // HTML draws two spaces as one, so every second one has to hold.
        let spaced = text.replacingOccurrences(of: "  ", with: " \u{00A0}")
        // Teams does not link a URL by itself. Code is left as it was typed.
        var out = format.link != nil || format.code ? HTMLText.escape(spaced) : HTMLText.linked(spaced)
        out = out.replacingOccurrences(of: "\u{2028}", with: "<br />")
        if format.code { out = "<code>\(out)</code>" }
        if format.strike { out = "<s>\(out)</s>" }
        if format.underline { out = "<u>\(out)</u>" }
        if format.italic { out = "<i>\(out)</i>" }
        if format.bold { out = "<b>\(out)</b>" }
        if let css = format.css { out = "<span style=\"\(quoted(css))\">\(out)</span>" }
        if let link = format.link { out = "<a href=\"\(quoted(link))\">\(out)</a>" }
        return out
    }

    /// An attribute's value. Read raw, so only the quotes around it can clash.
    private static func quoted(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - From HTML

/// Reads a message into the box. `HTMLText` draws the same HTML, but keeps only
/// what a row shows; this keeps what has to go back.
private struct RichReader {
    private let pieces: [HTMLText.Piece]
    private var at = 0
    private let out = NSMutableAttributedString()
    private var line = NSMutableAttributedString()
    /// Open tags that style text, innermost last.
    private var open: [(name: String, format: RichFormat)] = []
    private var lists: [RichBlock.Kind] = []
    private var quote = 0
    private var heading: Int?
    /// Line breaks owed inside a list item, once more text follows.
    private var breaks = 0
    /// Set by a mention's `span`. Teams stores the name without its @, and the
    /// CLI needs the @ to keep the mention.
    private var mention = false
    private var boxes = 0

    init(_ html: String) { pieces = HTMLText.pieces(html) }

    private var format: RichFormat { open.last?.format ?? RichFormat() }

    private var block: RichBlock {
        var block = RichBlock(quote: quote)
        if let list = lists.last {
            block.kind = list
            block.level = lists.count - 1
        } else if let heading {
            block.kind = .heading(heading)
        }
        return block
    }

    mutating func read() -> NSAttributedString {
        while at < pieces.count {
            let piece = pieces[at]
            at += 1
            switch piece {
            case .text(let character): append(character)
            case .tag(let tag, let raw): handle(tag, raw)
            }
        }
        flush()
        let blank = CharacterSet(charactersIn: "\n")
        while out.length > 0, out.string.unicodeScalars.last.map(blank.contains) == true {
            out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1))
        }
        while out.length > 0, out.string.unicodeScalars.first.map(blank.contains) == true {
            out.deleteCharacters(in: NSRange(location: 0, length: 1))
        }
        unlinkAddresses()
        return out
    }

    /// An address that links to itself is linked again on the way out. Keeping
    /// the old link would send a corrected address to the old place.
    private func unlinkAddresses() {
        out.enumerateAttribute(.richFormat, in: NSRange(location: 0, length: out.length)) { value, run, _ in
            guard var format = value as? RichFormat, let link = format.link, !format.code else { return }
            let shown = (out.string as NSString).substring(with: run)
            let href = HTMLText.escape(link.replacingOccurrences(of: "&amp;", with: "&"))
            guard HTMLText.linked(shown) == "<a href=\"\(href)\">\(HTMLText.escape(shown))</a>" else { return }
            format.link = nil
            out.addAttribute(.richFormat, value: format, range: run)
        }
    }

    private mutating func handle(_ tag: HTMLText.Tag, _ raw: String) {
        switch tag.name {
        case "p", "div":
            if lists.isEmpty { flush() } else if line.length > 0 { breaks = max(breaks, 1) }
        case "br":
            if !lists.isEmpty {
                if line.length > 0 { breaks += 1 }
            } else if line.length == 0 {
                emit(NSAttributedString(), block)
            } else {
                flush()
            }
        case "h1", "h2", "h3", "h4", "h5", "h6":
            flush()
            heading = tag.closing ? nil : Int(tag.name.dropFirst())
        case "ul", "ol":
            flush()
            if tag.closing {
                _ = lists.popLast()
            } else {
                lists.append(tag.name == "ul" ? .bullet : .numbered(tag["start"].flatMap(Int.init) ?? 1))
            }
        case "li":
            flush()
        case "blockquote":
            flush()
            if tag.closing {
                quote = max(quote - 1, 0)
            } else if tag["itemtype"]?.contains("schema.skype.com/") == true {
                _ = element(tag.name)
            } else {
                quote += 1
            }
        case "pre" where !tag.closing:
            flush()
            code(String(raw.dropFirst(4).dropLast()))
        case "table" where !tag.closing:
            flush()
            object(raw + element("table"), "Table")
            flush()
        case "hr":
            flush()
            object(raw, "Line")
            flush()
        case "script", "style", "head":
            if !tag.closing { _ = element(tag.name) }
        case "img" where RichText.isPicture(raw):
            object(raw, "Image")
        case "img":
            guard tag["itemtype"]?.contains("Emoji") == true, let alt = tag["alt"], !alt.isEmpty else { return }
            // A custom emoji is a picture with a name, not a character.
            if alt.unicodeScalars.allSatisfy(\.isASCII) { object(raw, alt) } else { alt.forEach { append($0) } }
        case "b", "strong", "i", "em", "u", "ins", "s", "strike", "del", "code", "a", "span", "font":
            style(tag)
        default:
            break
        }
    }

    private mutating func style(_ tag: HTMLText.Tag) {
        if tag.closing {
            if let last = open.lastIndex(where: { $0.name == tag.name }) { open.remove(at: last) }
            return
        }
        guard !tag.selfClosing else { return }
        var next = format
        switch tag.name {
        case "b", "strong": next.bold = true
        case "i", "em": next.italic = true
        case "u", "ins": next.underline = true
        case "s", "strike", "del": next.strike = true
        case "code": next.code = true
        case "a": next.link = tag["href"]
        default: break
        }
        let css = [next.css, tag["style"], tag["color"].map { "color:\($0)" }]
            .compactMap { $0?.trimmingCharacters(in: CharacterSet(charactersIn: "; ")) }
            .filter { !$0.isEmpty }
        next.css = css.isEmpty ? nil : css.joined(separator: "; ")
        if tag["itemtype"]?.contains("schema.skype.com/Mention") == true { mention = true }
        open.append((tag.name, next))
    }

    /// The source up to the closing tag of the element just opened, with it.
    private mutating func element(_ name: String) -> String {
        var depth = 1
        var source = ""
        while at < pieces.count, depth > 0 {
            switch pieces[at] {
            case .text(let character): source += HTMLText.escape(String(character))
            case .tag(let tag, let raw):
                source += raw
                if tag.name == name, !tag.selfClosing { depth += tag.closing ? -1 : 1 }
            }
            at += 1
        }
        return source
    }

    private mutating func code(_ attributes: String) {
        var source = ""
        reading: while at < pieces.count {
            let piece = pieces[at]
            at += 1
            switch piece {
            case .text(let character): source.append(character == "\u{00A0}" ? " " : character)
            case .tag(let tag, _):
                if tag.name == "br" { source.append("\n") }
                if tag.name == "pre", tag.closing { break reading }
            }
        }
        boxes += 1
        let block = RichBlock(kind: .code(attributes, boxes), quote: quote)
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .newlines).components(separatedBy: "\n")
        for text in lines {
            emit(NSAttributedString(string: text, attributes: [.richFormat: RichFormat()]), block)
        }
    }

    private mutating func object(_ raw: String, _ label: String) {
        owed()
        line.append(NSAttributedString(
            string: "\u{FFFC}", attributes: [.richRaw: raw, .richLabel: label, .richFormat: RichFormat()]
        ))
    }

    private mutating func owed() {
        guard breaks > 0 else { return }
        line.append(NSAttributedString(
            string: String(repeating: "\u{2028}", count: breaks), attributes: [.richFormat: RichFormat()]
        ))
        breaks = 0
    }

    private mutating func append(_ character: Character) {
        var text = String(character)
        if character.isWhitespace, character != "\u{00A0}" {
            // HTML draws a run of spaces as one, and none at the start of a line.
            guard let last = line.string.last, !last.isWhitespace || last == "\u{00A0}", breaks == 0
            else { return }
            text = " "
        } else if mention {
            mention = false
            if character != "@" { text = "@" + text }
        }
        owed()
        line.append(NSAttributedString(string: text, attributes: [.richFormat: format]))
    }

    private mutating func flush() {
        breaks = 0
        defer { line = NSMutableAttributedString() }
        guard line.length > 0 else { return }
        if line.string.hasSuffix(" ") {
            line.deleteCharacters(in: NSRange(location: line.length - 1, length: 1))
        }
        // Teams writes a blank line as a paragraph holding one hard space.
        let blank = line.string.allSatisfy(\.isWhitespace)
        if blank, !lists.isEmpty { return }
        emit(blank ? NSAttributedString() : line, block)
    }

    private func emit(_ line: NSAttributedString, _ block: RichBlock) {
        let whole = NSMutableAttributedString(attributedString: line)
        whole.append(NSAttributedString(string: "\n", attributes: [.richFormat: RichFormat()]))
        whole.addAttribute(.richBlock, value: block, range: NSRange(location: 0, length: whole.length))
        out.append(whole)
    }
}
