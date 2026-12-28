import Foundation

/// A styled run inside one line.
enum Inline: Hashable, Sendable {
    case plain(String)
    case bold(String)
    case italic(String)
    case code(String)
    case link(String, String)
    /// A picture nobody can fetch: no source, or one no Teams host serves.
    case attachment(String)
    /// Text the sender coloured or sized with a `style` of their own.
    case tinted(String, Tint)
}

/// How the sender styled a run of text.
struct Tint: Hashable, Sendable {
    /// `0xRRGGBB`.
    var color: UInt32?
    /// CSS pixels, as Teams writes it. Teams draws its body text at 14.
    var size: Double?
    var bold = false
    var italic = false
    var underline = false
    var strike = false

    init(style: String?, color: String? = nil) {
        self.color = color.flatMap(Self.color(css:))
        for declaration in (style ?? "").split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces).lowercased()
            switch parts[0].trimmingCharacters(in: .whitespaces).lowercased() {
            case "color": self.color = Self.color(css: value) ?? self.color
            case "font-size": size = Self.pixels(css: value) ?? size
            default: break
            }
        }
    }

    var isEmpty: Bool { color == nil && size == nil && !underline && !strike }

    /// The inner style wins, the way CSS cascades.
    func over(_ outer: Tint) -> Tint {
        var merged = self
        merged.color = color ?? outer.color
        merged.size = size ?? outer.size
        merged.underline = underline || outer.underline
        merged.strike = strike || outer.strike
        return merged
    }

    /// The size this run takes in a line whose own text is `base` points.
    /// Clamped, so a message cannot fill the window with one word.
    func points(base: CGFloat) -> CGFloat {
        guard let size else { return base }
        return base * CGFloat(min(max(size, 9), 28)) / 14
    }

    private static func color(css: String) -> UInt32? {
        let css = css.trimmingCharacters(in: .whitespaces).lowercased()
        if css.hasPrefix("#") {
            var digits = String(css.dropFirst())
            if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
            guard digits.count == 6 else { return nil }
            return UInt32(digits, radix: 16)
        }
        guard css.hasPrefix("rgb"), let open = css.firstIndex(of: "("),
              let close = css.firstIndex(of: ")")
        else { return nil }
        let channels = css[css.index(after: open)..<close].split(separator: ",")
            .prefix(3).compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard channels.count == 3 else { return nil }
        return channels.reduce(0) { $0 << 8 | UInt32(min(max($1, 0), 255)) }
    }

    private static func pixels(css: String) -> Double? {
        if css.hasSuffix("px") { return Double(css.dropLast(2)) }
        if css.hasSuffix("pt") { return Double(css.dropLast(2)).map { $0 * 4 / 3 } }
        return nil
    }
}

/// An inline picture, and what it takes to fetch it.
struct Picture: Hashable {
    let url: URL
    let alt: String
    /// What the message says it measures, so the space it will take can be held
    /// before the bytes arrive.
    let width: Double?
    let height: Double?
    /// Set on an image shared as a file. Its bytes sit on SharePoint, which
    /// only `chats download-file` reaches, and that command needs the chat.
    private(set) var chat: String?
    /// Set on one of yours that has not come back yet. It is never fetched.
    private(set) var outgoing: OutgoingPicture.ID?

    /// Teams serves inline images from its own hosts, and the fetch carries the
    /// account's token. A message can name any host it likes, so only these.
    private static let hosts = ["skype.com", "teams.microsoft.com"]

    init?(src: String, alt: String, width: Double?, height: Double?) {
        if src.hasPrefix("cid:"), let id = UUID(uuidString: String(src.dropFirst(4))),
           let url = URL(string: src) {
            self.url = url
            self.alt = alt
            self.width = width
            self.height = height
            outgoing = id
            return
        }
        guard let url = URL(string: src), url.scheme == "https", let host = url.host() else {
            return nil
        }
        guard Self.hosts.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) else {
            return nil
        }
        self.url = url
        self.alt = alt
        self.width = width
        self.height = height
    }

    /// Nil for a file that is not an image, or that names no URL to fetch.
    init?(file: Attachment, in chat: String) {
        guard file.isImage, !chat.isEmpty, let url = URL(string: file.source), url.scheme == "https"
        else { return nil }
        self.url = url
        alt = file.name
        width = nil
        height = nil
        self.chat = chat
    }

    /// The view Teams serves an image at its own size. The one a message names
    /// is capped at 800px across, which is plenty in a row and soft blown up.
    private static let fullView = "imgpsh_fullsize_anim"

    /// The same picture at its own size, for the viewer. Anything that is not
    /// a Teams object — an emoticon, a GIF — has no other size and stays as it is.
    var full: Picture {
        guard url.lastPathComponent != Self.fullView,
              url.deletingLastPathComponent().lastPathComponent == "views"
        else { return self }
        let bigger = url.deletingLastPathComponent().appending(path: Self.fullView)
        return Picture(src: bigger.absoluteString, alt: alt, width: width, height: height) ?? self
    }

    /// The file the bytes are cached under: the object and the view it asks
    /// for, which is everything that decides them.
    var key: String {
        if let outgoing { return "outgoing-\(outgoing.uuidString)" }
        let tail = url.pathComponents.filter { $0 != "/" }.suffix(3).joined(separator: "-")
        return (chat == nil ? "" : "file-") + String(tail.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" })
    }
}

/// A block of a rendered message.
struct HTMLBlock: Identifiable, Sendable {
    enum Kind {
        case paragraph([Inline])
        case bullet([Inline])
        /// An item of an ordered list. The number is nil on the lines after
        /// its first one.
        case numbered(Int?, [Inline])
        /// Code set apart from the text, with its line breaks and indentation.
        case code(String)
        case table([[Cell]])
        /// A blank line the sender left between two blocks.
        case gap
        /// A reply quote. The author is empty on a forward.
        case quote(String, [HTMLBlock])
        /// A blockquote that quotes nobody. Teams draws it as a box around the
        /// sender's own words, which is how a card is sent.
        case card([HTMLBlock])
        case image(Picture)
    }

    struct Cell: Equatable, Sendable {
        var blocks: [HTMLBlock] = []
        var header = false
    }

    let id: Int
    let kind: Kind
    /// How deep a list item sits, from zero.
    var level = 0
}

extension HTMLBlock {
    /// Every picture in these blocks, quoted ones included, in reading order.
    /// What the viewer steps through when one of them is clicked.
    static func pictures(in blocks: [HTMLBlock]) -> [Picture] {
        blocks.flatMap { block -> [Picture] in
            switch block.kind {
            case .image(let picture): return [picture]
            case .quote(_, let quoted), .card(let quoted): return pictures(in: quoted)
            case .table(let rows): return rows.joined().flatMap { pictures(in: $0.blocks) }
            case .paragraph, .bullet, .numbered, .code, .gap: return []
            }
        }
    }
}

extension HTMLBlock {
    /// Whether an edit leaves this block alone.
    var isKeptByEdit: Bool {
        switch kind {
        case .quote, .image: return true
        default: return false
        }
    }
}

/// The id is where the block sits in the message, not part of what it says, so
/// two blocks that read the same are the same block.
extension HTMLBlock: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind && lhs.level == rhs.level
    }
}

extension HTMLBlock.Kind: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.paragraph(let a), .paragraph(let b)): return a == b
        case (.bullet(let a), .bullet(let b)): return a == b
        case (.numbered(let a, let x), .numbered(let b, let y)): return a == b && x == y
        case (.code(let a), .code(let b)): return a == b
        case (.table(let a), .table(let b)): return a == b
        case (.gap, .gap): return true
        case (.quote(let a, let x), .quote(let b, let y)): return a == b && x == y
        case (.card(let a), .card(let b)): return a == b
        case (.image(let a), .image(let b)): return a == b
        default: return false
        }
    }
}

/// Turns the HTML Teams puts in a message into blocks of styled runs.
///
/// `NSAttributedString(html:)` would do this, but it spins up WebKit per
/// message and gives back fonts and colours that are not the app's.
enum HTMLText {
    /// Tags whose content is dropped rather than rendered.
    private static let opaque: Set<String> = ["script", "style", "head"]

    static func render(_ html: String) -> [HTMLBlock] {
        var parser = Parser(Array(html))
        return numbered(parser.parse())
    }

    static func numbered(_ blocks: [HTMLBlock]) -> [HTMLBlock] {
        blocks.enumerated().map { HTMLBlock(id: $0.offset, kind: $0.element.kind, level: $0.element.level) }
    }

    /// Wraps text that is already plain — the watch stream strips its own HTML.
    static func plain(_ text: String) -> [HTMLBlock] {
        var id = 0
        return text.split(separator: "\n").compactMap { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            defer { id += 1 }
            return HTMLBlock(id: id, kind: .paragraph([.plain(line)]))
        }
    }

    private static let links = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    /// Teams links a URL in its own composer, before sending, so the service
    /// stores whatever arrives. Without the tag a URL lands as plain text.
    static func linked(_ line: String) -> String {
        guard let links else { return escape(line) }
        let whole = NSRange(line.startIndex..., in: line)
        var out = ""
        var from = line.startIndex
        for match in links.matches(in: line, range: whole) {
            guard let url = match.url,
                  ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? ""),
                  let range = Range(match.range, in: line)
            else { continue }
            out += escape(String(line[from..<range.lowerBound]))
            let shown = escape(String(line[range]))
            out += "<a href=\"\(escape(url.absoluteString))\">\(shown)</a>"
            from = range.upperBound
        }
        return out + escape(String(line[from...]))
    }

    /// One tag or one character, for `RichText`, which reads the same HTML.
    enum Piece {
        case text(Character)
        /// The tag, and the source it was read from.
        case tag(Tag, String)
    }

    static func pieces(_ html: String) -> [Piece] {
        var parser = Parser(Array(html))
        return parser.pieces()
    }

    static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(character)
            }
        }
        return out
    }

    private struct Parser {
        private let chars: [Character]
        private var i = 0
        private var blocks: [HTMLBlock] = []
        private var runs: [Inline] = []
        private var text = ""
        private var bold = 0
        private var italic = 0
        private var code = 0
        private var href: String?
        /// One entry per open tag that can carry a style, so a closing tag
        /// takes back exactly the style its own opening tag set.
        private var tints: [Tint] = []
        private var inItem = false
        /// One entry per open list: the next number, or nil for bullets.
        private var lists: [Int?] = []
        /// The number the open item has still to show.
        private var number: Int?
        /// Whether the open block holds a `&nbsp;`, which is how Teams writes
        /// a blank line.
        private var padded = false

        init(_ chars: [Character], bold: Bool = false) {
            self.chars = chars
            self.bold = bold ? 1 : 0
        }

        mutating func pieces() -> [Piece] {
            var pieces: [Piece] = []
            while i < chars.count {
                let start = i
                if chars[i] == "<", let tag = readTag() {
                    pieces.append(.tag(tag, String(chars[start..<i])))
                } else if chars[i] == "&" {
                    pieces.append(.text(readEntity()))
                } else {
                    pieces.append(.text(chars[i]))
                    i += 1
                }
            }
            return pieces
        }

        mutating func parse() -> [HTMLBlock] {
            while i < chars.count {
                if chars[i] == "<", let tag = readTag() {
                    handle(tag)
                } else if chars[i] == "&" {
                    append(readEntity())
                } else {
                    append(chars[i])
                    i += 1
                }
            }
            flushBlock()
            if case .gap = blocks.last?.kind { blocks.removeLast() }
            return blocks
        }

        private mutating func put(_ kind: HTMLBlock.Kind, level: Int = 0) {
            blocks.append(HTMLBlock(id: blocks.count, kind: kind, level: level))
        }

        private mutating func handle(_ tag: Tag) {
            switch tag.name {
            case "p", "div":
                flushBlock()
            case "br":
                // A break with nothing before it on its line is a blank line.
                if runs.isEmpty, text.isEmpty { padded = true }
                flushBlock()
            case "h1", "h2", "h3", "h4", "h5", "h6":
                flushBlock()
                heading(tag)
            case "ul", "ol":
                flushBlock()
                if tag.closing {
                    _ = lists.popLast()
                } else {
                    lists.append(tag.name == "ol" ? tag["start"].flatMap(Int.init) ?? 1 : nil)
                }
            case "li":
                flushBlock()
                inItem = !tag.closing
                number = nil
                if !tag.closing, let next = lists.last ?? nil {
                    number = next
                    lists[lists.count - 1] = next &+ 1
                }
            case "table" where !tag.closing:
                table()
            case "b", "strong":
                flushRun()
                bold += tag.closing ? -1 : 1
                tint(tag)
            case "span", "font":
                tint(tag)
            case "u", "ins", "s", "strike", "del":
                tint(tag)
            case "i", "em":
                flushRun()
                italic += tag.closing ? -1 : 1
            case "pre" where !tag.closing:
                flushBlock()
                var inner = Parser(takeElement("pre"))
                let source = inner.verbatim()
                if !source.isEmpty { put(.code(source)) }
            case "code":
                flushRun()
                code += tag.closing ? -1 : 1
            case "a":
                flushRun()
                href = tag.closing ? nil : tag["href"]
            case "img":
                image(tag)
            case "blockquote" where !tag.closing:
                quote(tag)
            case let name where opaque.contains(name) && !tag.closing:
                skipTo(name)
            default:
                break
            }
        }

        /// Teams wraps emoji and mentions in a bare `span`, so the run is only
        /// cut where the style really changes.
        private mutating func tint(_ tag: Tag) {
            let before = styled
            if tag.closing {
                _ = tints.popLast()
            } else if !tag.selfClosing {
                var tint = Tint(style: tag["style"], color: tag["color"])
                tint.underline = ["u", "ins"].contains(tag.name)
                tint.strike = ["s", "strike", "del"].contains(tag.name)
                tints.append(tint)
            }
            guard styled != before else { return }
            let after = tints
            tints = before.map { [$0] } ?? []
            flushRun()
            tints = after
        }

        private mutating func heading(_ tag: Tag) {
            if tag.closing {
                bold -= 1
                _ = tints.popLast()
            } else {
                bold += 1
                let size = ["h1": 20, "h2": 18, "h3": 16][tag.name] ?? 14
                tints.append(Tint(style: "font-size:\(size)px"))
            }
        }

        /// The characters as they are, spaces included, with the tags dropped.
        private mutating func verbatim() -> String {
            var source = ""
            while i < chars.count {
                if chars[i] == "<", let tag = readTag() {
                    if tag.name == "br" { source.append("\n") }
                } else if chars[i] == "&" {
                    source.append(readEntity())
                } else {
                    source.append(chars[i])
                    i += 1
                }
            }
            return source.replacingOccurrences(of: "\u{00A0}", with: " ")
                .trimmingCharacters(in: .newlines)
        }

        /// The most columns one cell may claim: the sender picks the number.
        private static let widestSpan = 20

        private mutating func table() {
            flushBlock()
            var inner = Parser(takeElement("table"))
            let rows = inner.rows()
            let columns = rows.map(\.count).max() ?? 0
            guard columns > 0 else { return }
            put(.table(rows.map { row in
                row + Array(repeating: HTMLBlock.Cell(), count: columns - row.count)
            }))
        }

        private mutating func rows() -> [[HTMLBlock.Cell]] {
            var rows: [[HTMLBlock.Cell]] = []
            while i < chars.count {
                guard chars[i] == "<", let tag = readTag() else {
                    i += 1
                    continue
                }
                guard !tag.closing else { continue }
                if tag.name == "tr" { rows.append([]) }
                guard tag.name == "td" || tag.name == "th" else { continue }
                if rows.isEmpty { rows.append([]) }
                // Teams has no `th` of its own: a shaded first row is the header.
                let shaded = rows.count == 1 && tag["style"]?.contains("background") == true
                var content = Parser(takeElement(tag.name), bold: tag.name == "th")
                let cell = HTMLBlock.Cell(
                    blocks: numbered(content.parse()), header: tag.name == "th" || shaded
                )
                let span = min(max(tag["colspan"].flatMap(Int.init) ?? 1, 1), Self.widestSpan)
                rows[rows.count - 1].append(cell)
                for _ in 1..<span {
                    rows[rows.count - 1].append(HTMLBlock.Cell(header: cell.header))
                }
            }
            return rows.filter { !$0.isEmpty }
        }

        /// Teams wraps every emoji in an `<img>` carrying the character itself
        /// in `alt`, so those render as text and only real pictures are fetched.
        private mutating func image(_ tag: Tag) {
            let alt = tag["alt"] ?? ""
            if tag["itemtype"]?.contains("Emoji") == true, !alt.isEmpty {
                append(contentsOf: alt)
                return
            }
            let picture = (tag["src"] ?? tag["itemid"]).flatMap {
                Picture(
                    src: $0,
                    alt: alt.isEmpty ? "image" : alt,
                    width: tag["width"].flatMap(Double.init),
                    height: tag["height"].flatMap(Double.init)
                )
            }
            guard let picture else {
                flushRun()
                runs.append(.attachment(alt.isEmpty ? "image" : alt))
                return
            }
            // A picture is its own block: it cannot ride inside a line of text.
            flushBlock()
            put(.image(picture))
        }

        private mutating func quote(_ tag: Tag) {
            flushBlock()
            let inner = takeElement("blockquote")
            var nested = Parser(inner)
            var quoted = nested.parse()
            // A reply opens with the author's name in a `<strong>` of its own.
            // Lift it out, or every quote starts with a stray bold line. A card
            // can open in bold too, but inside a paragraph.
            var author = ""
            let names = tag["itemtype"] != nil
                || String(inner.drop(while: \.isWhitespace).prefix(7)).lowercased() == "<strong"
            if names, case .paragraph(let first) = quoted.first?.kind,
               case .bold(let name) = first.first, first.count == 1 {
                author = name
                quoted.removeFirst()
            }
            let body = numbered(quoted)
            guard !body.isEmpty || !author.isEmpty else { return }
            if author.isEmpty, tag["itemtype"] == nil {
                put(.card(body))
            } else {
                put(.quote(author, body))
            }
        }

        /// The characters inside the element just opened, with `i` left after
        /// its closing tag. Counts nesting so an inner quote does not end it.
        private mutating func takeElement(_ name: String) -> [Character] {
            let start = i
            var depth = 1
            while i < chars.count {
                let mark = i
                guard chars[i] == "<", let tag = readTag() else {
                    i += 1
                    continue
                }
                guard tag.name == name else { continue }
                if tag.closing {
                    depth -= 1
                    if depth == 0 { return Array(chars[start..<mark]) }
                } else if !tag.selfClosing {
                    depth += 1
                }
            }
            return Array(chars[start..<chars.count])
        }

        private mutating func skipTo(_ name: String) {
            _ = takeElement(name)
        }

        private mutating func append(_ c: Character) {
            // HTML collapses runs of whitespace, and Teams messages carry plenty
            // of it between tags.
            guard c.isWhitespace || c == "\u{00A0}" else {
                text.append(c)
                return
            }
            if c == "\u{00A0}" { padded = true }
            if text.last == " " { return }
            // A block never opens on a space, but the gap between two styled
            // runs is real: dropping it glues "bold" to the word after it.
            if text.isEmpty, runs.isEmpty { return }
            text.append(" ")
        }

        private mutating func append(contentsOf s: String) {
            for c in s { append(c) }
        }

        private mutating func flushRun() {
            let body = text
            text = ""
            guard !body.isEmpty else { return }
            if let href {
                runs.append(.link(body, href))
            } else if code > 0 {
                runs.append(.code(body))
            } else if var tint = styled ?? (bold > 0 && italic > 0 ? Tint(style: nil) : nil) {
                tint.bold = bold > 0
                tint.italic = italic > 0
                runs.append(.tinted(body, tint))
            } else if bold > 0 {
                runs.append(.bold(body))
            } else if italic > 0 {
                runs.append(.italic(body))
            } else {
                runs.append(.plain(body))
            }
        }

        /// What the open tags add up to, if they set anything at all.
        private var styled: Tint? {
            let merged = tints.reduce(Tint(style: nil)) { $1.over($0) }
            return merged.isEmpty ? nil : merged
        }

        private mutating func flushBlock() {
            flushRun()
            defer {
                runs = []
                padded = false
            }
            guard let trimmed = trim(runs) else {
                if padded, !inItem { gap() }
                return
            }
            if !inItem {
                put(.paragraph(trimmed))
            } else if lists.last ?? nil != nil {
                put(.numbered(number, trimmed), level: max(lists.count - 1, 0))
                number = nil
            } else {
                put(.bullet(trimmed), level: max(lists.count - 1, 0))
            }
        }

        /// Only between two blocks, and only one: Teams pads messages with
        /// blank lines at either end and after a quote.
        private mutating func gap() {
            switch blocks.last?.kind {
            case nil, .gap, .quote: return
            default: put(.gap)
            }
        }

        /// Drops the spaces left at either end by the tags, and blocks that
        /// held nothing but a `&nbsp;` spacer.
        private func trim(_ runs: [Inline]) -> [Inline]? {
            var runs = runs
            while let first = runs.first, first.body.trimmingCharacters(in: .whitespaces).isEmpty {
                runs.removeFirst()
            }
            while let last = runs.last, last.body.trimmingCharacters(in: .whitespaces).isEmpty {
                runs.removeLast()
            }
            guard !runs.isEmpty else { return nil }
            if let first = runs.first, case .plain(let s) = first, s.hasPrefix(" ") {
                runs[0] = .plain(String(s.dropFirst()))
            }
            if let last = runs.last, case .plain(let s) = last, s.hasSuffix(" ") {
                runs[runs.count - 1] = .plain(String(s.dropLast()))
            }
            return runs
        }

        /// A tag at `i`, with `i` left after its `>`. Nil when the `<` opens no
        /// tag, which happens in text people typed.
        private mutating func readTag() -> Tag? {
            var j = i + 1
            var closing = false
            if j < chars.count, chars[j] == "/" {
                closing = true
                j += 1
            }
            var name = ""
            while j < chars.count, chars[j].isLetter || chars[j].isNumber {
                name.append(chars[j])
                j += 1
            }
            guard !name.isEmpty else { return nil }

            var attributes: [String: String] = [:]
            var selfClosing = false
            while j < chars.count, chars[j] != ">" {
                if chars[j] == "/" {
                    selfClosing = true
                    j += 1
                    continue
                }
                guard chars[j].isLetter else {
                    j += 1
                    continue
                }
                var key = ""
                while j < chars.count, chars[j] != "=", chars[j] != ">", !chars[j].isWhitespace {
                    key.append(chars[j])
                    j += 1
                }
                var value = ""
                if j < chars.count, chars[j] == "=" {
                    j += 1
                    if j < chars.count, chars[j] == "\"" || chars[j] == "'" {
                        let quote = chars[j]
                        j += 1
                        while j < chars.count, chars[j] != quote {
                            value.append(chars[j])
                            j += 1
                        }
                        j += 1
                    } else {
                        while j < chars.count, !chars[j].isWhitespace, chars[j] != ">" {
                            value.append(chars[j])
                            j += 1
                        }
                    }
                }
                attributes[key.lowercased()] = value
            }
            guard j < chars.count else { return nil }
            i = j + 1
            return Tag(
                name: name.lowercased(),
                closing: closing,
                selfClosing: selfClosing,
                attributes: attributes
            )
        }

        /// The character an entity stands for, with `i` left after its `;`.
        /// Anything unrecognised comes back as the bare `&` it started with.
        private mutating func readEntity() -> Character {
            var j = i + 1
            var name = ""
            while j < chars.count, chars[j] != ";", name.count < 10, !chars[j].isWhitespace {
                name.append(chars[j])
                j += 1
            }
            guard j < chars.count, chars[j] == ";" else {
                i += 1
                return "&"
            }
            guard let c = Self.entity(name) else {
                i += 1
                return "&"
            }
            i = j + 1
            return c
        }

        static func entity(_ name: String) -> Character? {
            switch name.lowercased() {
            case "amp": return "&"
            case "lt": return "<"
            case "gt": return ">"
            case "quot": return "\""
            case "apos", "#39": return "'"
            case "nbsp": return "\u{00A0}"
            default: break
            }
            guard name.hasPrefix("#") else { return nil }
            let digits = name.dropFirst()
            let value: UInt32?
            if digits.hasPrefix("x") || digits.hasPrefix("X") {
                value = UInt32(digits.dropFirst(), radix: 16)
            } else {
                value = UInt32(digits)
            }
            return value.flatMap(Unicode.Scalar.init).map(Character.init)
        }
    }

    struct Tag {
        let name: String
        let closing: Bool
        let selfClosing: Bool
        let attributes: [String: String]

        subscript(_ key: String) -> String? { attributes[key] }
    }
}

extension Inline {
    /// Where a link run points, if anywhere the window should open.
    ///
    /// Only the schemes a message has any business carrying: a chat is not
    /// allowed to hand the browser a `file:` or a `javascript:` URL.
    static let schemes: Set<String> = ["http", "https", "mailto", "tel"]

    var destination: URL? {
        guard case .link(_, let href) = self else { return nil }
        let url = URL(string: href)
            ?? href.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URL.init)
        guard let url, let scheme = url.scheme?.lowercased(), Self.schemes.contains(scheme) else {
            return nil
        }
        return url
    }

    /// The characters of the run, whatever its style.
    var body: String {
        switch self {
        case .plain(let s), .bold(let s), .italic(let s), .code(let s), .attachment(let s):
            return s
        case .tinted(let s, _):
            return s
        case .link(let s, _):
            return s
        }
    }
}
