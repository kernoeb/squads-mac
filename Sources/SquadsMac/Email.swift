import Foundation

/// What an email card shows of an .eml shared to a chat.
struct Email: Equatable, Sendable {
    var subject: String
    var from: String
    var date: Date?
    var preview: String
    /// The whole text, for the card unfolded.
    var body: String = ""
}

/// Reads the little of a MIME message a card needs: three headers and the
/// opening lines of its text.
///
/// The bytes are held as Latin-1, one character per byte, so a body in any
/// charset survives until its part says which one it is.
enum EML {
    static func parse(_ data: Data) -> Email? {
        guard let raw = String(data: data, encoding: .isoLatin1) else { return nil }
        let (headers, body) = split(raw.replacingOccurrences(of: "\r\n", with: "\n"))
        guard !headers.isEmpty else { return nil }
        let from = headers["from"].map { name(in: words($0)) } ?? ""
        let text = tidy(text(headers: headers, body: body) ?? "")
        return Email(
            subject: headers["subject"].map(words)?.trimmingCharacters(in: .whitespaces) ?? "",
            from: from,
            date: headers["date"].flatMap(date),
            preview: preview(of: text),
            body: text
        )
    }

    /// Headers, unfolded and keyed in lower case, and what follows them.
    static func split(_ message: String) -> (headers: [String: String], body: String) {
        let end = message.range(of: "\n\n")
        let head = end.map { String(message[..<$0.lowerBound]) } ?? message
        let body = end.map { String(message[$0.upperBound...]) } ?? ""
        var headers: [String: String] = [:]
        var last: String?
        for line in head.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.first == " " || line.first == "\t", let last {
                headers[last, default: ""] += " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                // The first one counts: a forwarded message repeats them lower down.
                guard headers[key] == nil else { last = nil; continue }
                headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                last = key
            }
        }
        return (headers, body)
    }

    /// The readable text of a part: plain text first, HTML with its tags
    /// taken out when there is no plain text.
    static func text(headers: [String: String], body: String) -> String? {
        let type = (headers["content-type"] ?? "text/plain").lowercased()
        if type.hasPrefix("multipart/") {
            guard let boundary = parameter("boundary", in: headers["content-type"] ?? "") else {
                return nil
            }
            let parts = body.components(separatedBy: "--" + boundary).dropFirst()
                .filter { !$0.hasPrefix("--") }
                .map { split($0.hasPrefix("\n") ? String($0.dropFirst()) : $0) }
            let plain = parts.first { ($0.headers["content-type"] ?? "text/plain").lowercased().hasPrefix("text/plain") }
            if let plain, let text = text(headers: plain.headers, body: plain.body) { return text }
            for part in parts {
                if let text = text(headers: part.headers, body: part.body) { return text }
            }
            return nil
        }
        guard type.hasPrefix("text/plain") || type.hasPrefix("text/html") else { return nil }
        let bytes = decoded(body, encoding: headers["content-transfer-encoding"] ?? "")
        let text = string(bytes, charset: parameter("charset", in: type) ?? "utf-8")
        return type.hasPrefix("text/html") ? stripped(text) : text
    }

    /// Inline pictures out, trailing spaces off, and no more than one blank
    /// line in a row: Outlook's plain text is generous with all three.
    static func tidy(_ text: String) -> String {
        let bare = text.replacingOccurrences(of: #"\[cid:[^\]]*\]"#, with: "", options: .regularExpression)
        var lines: [String] = []
        for line in bare.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = String(line.reversed().drop { $0 == " " || $0 == "\t" }.reversed())
            if trimmed.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(trimmed)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A few lines of the body, up to where it starts quoting an older message.
    static func preview(of text: String) -> String {
        var lines: [String] = []
        for line in text.split(separator: "\n") {
            let tidy = line.trimmingCharacters(in: .whitespaces)
            if tidy.hasPrefix(">") || tidy.hasPrefix("De :") || tidy.hasPrefix("From:") { break }
            if tidy.allSatisfy({ $0 == "_" || $0 == "-" }) { continue }
            lines.append(tidy)
            if lines.count == 4 { break }
        }
        let joined = lines.joined(separator: " ")
        return joined.count > 240 ? String(joined.prefix(240)) + "…" : joined
    }

    // MARK: - Encodings

    /// RFC 2047 encoded words, which is how a header carries anything but ASCII.
    static func words(_ value: String) -> String {
        let pattern = try! NSRegularExpression(pattern: #"=\?([^?]+)\?([QqBb])\?([^?]*)\?=(\s+(?==\?))?"#)
        var out = ""
        var at = value.startIndex
        for match in pattern.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
            guard let whole = Range(match.range, in: value),
                  let charset = Range(match.range(at: 1), in: value),
                  let kind = Range(match.range(at: 2), in: value),
                  let payload = Range(match.range(at: 3), in: value)
            else { continue }
            out += value[at..<whole.lowerBound]
            let text = String(value[payload])
            let bytes = value[kind].uppercased() == "B"
                ? Data(base64Encoded: padded(text)) ?? Data()
                : quoted(text.replacingOccurrences(of: "_", with: " "))
            out += string(bytes, charset: String(value[charset]))
            at = whole.upperBound
        }
        return out + value[at...]
    }

    static func decoded(_ body: String, encoding: String) -> Data {
        switch encoding.lowercased().trimmingCharacters(in: .whitespaces) {
        case "base64":
            let compact = body.filter { !$0.isWhitespace }
            return Data(base64Encoded: padded(compact)) ?? Data()
        case "quoted-printable":
            return quoted(body.replacingOccurrences(of: "=\n", with: ""))
        default:
            return body.data(using: .isoLatin1) ?? Data()
        }
    }

    /// `=XX` to the byte it names. Everything else is a Latin-1 character,
    /// which is one byte already.
    static func quoted(_ text: String) -> Data {
        var bytes: [UInt8] = []
        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i < scalars.count {
            if scalars[i] == "=", i + 2 < scalars.count,
               let byte = UInt8(String(scalars[i + 1]) + String(scalars[i + 2]), radix: 16) {
                bytes.append(byte)
                i += 3
            } else {
                bytes.append(UInt8(truncatingIfNeeded: scalars[i].value))
                i += 1
            }
        }
        return Data(bytes)
    }

    static func string(_ bytes: Data, charset: String) -> String {
        let name = charset.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) as CFString
        let cf = CFStringConvertIANACharSetNameToEncoding(name)
        let encoding = cf == kCFStringEncodingInvalidId
            ? String.Encoding.utf8
            : String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        return String(data: bytes, encoding: encoding)
            ?? String(data: bytes, encoding: .isoLatin1) ?? ""
    }

    private static func padded(_ base64: String) -> String {
        base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)
    }

    static func parameter(_ name: String, in header: String) -> String? {
        let pattern = try! NSRegularExpression(
            pattern: name + #"\s*=\s*(?:"([^"]*)"|([^;\s]+))"#, options: [.caseInsensitive]
        )
        let range = NSRange(header.startIndex..., in: header)
        guard let match = pattern.firstMatch(in: header, range: range) else { return nil }
        let value = Range(match.range(at: 1), in: header) ?? Range(match.range(at: 2), in: header)
        return value.map { String(header[$0]) }
    }

    /// "Moreno Yohann <yohann.moreno@example.com>" to the name, or the address
    /// when there is no name.
    static func name(in from: String) -> String {
        guard let open = from.firstIndex(of: "<") else { return from.trimmingCharacters(in: .whitespaces) }
        let name = from[..<open].trimmingCharacters(in: CharacterSet(charactersIn: "\" ").union(.whitespaces))
        if !name.isEmpty { return name }
        return from[from.index(after: open)...].trimmingCharacters(in: CharacterSet(charactersIn: "> "))
    }

    static func date(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // A comment such as "(UTC)" can trail the zone.
        let tidy = value.components(separatedBy: " (").first ?? value
        for pattern in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z"] {
            formatter.dateFormat = pattern
            if let date = formatter.date(from: tidy) { return date }
        }
        return nil
    }

    /// Tags out, the common entities back, for a message with no plain text.
    static func stripped(_ html: String) -> String {
        var text = html.replacingOccurrences(
            // Across lines: Outlook's style block runs over dozens of them.
            of: #"(?s)<(style|script)[^>]*>.*?</\1>"#, with: " ",
            options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(
            of: #"<(br|/p|/div|/tr)[^>]*>"#, with: "\n", options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, char) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'"] {
            text = text.replacingOccurrences(of: entity, with: char)
        }
        return text
    }
}
