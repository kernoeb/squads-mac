import Foundation

/// A folder of the Outlook mailbox, as `mail folders` gives it.
struct MailFolder: Identifiable, Equatable, Decodable, Sendable {
    let id: String
    let name: String
    let unread: Int
    let total: Int

    /// The CLI names no folder as the inbox and Graph only gives its name in
    /// the mailbox's own language, so the inbox is asked for by its well-known
    /// name and found in the list by this.
    static let inbox = "inbox"
    static let inboxNames: Set<String> = [
        "inbox", "boîte de réception", "posteingang", "bandeja de entrada",
        "posta in arrivo", "caixa de entrada", "postvak in",
    ]

    var isInbox: Bool { Self.inboxNames.contains(name.lowercased()) }
}

/// One email, as `mail list` gives it. The list carries the whole body, so
/// opening a message runs no command.
struct Mail: Identifiable, Equatable, Sendable {
    let id: String
    let subject: String
    let preview: String
    let body: String
    let isHTML: Bool
    let fromName: String
    let fromAddress: String
    let to: [String]
    let cc: [String]
    let received: Date?
    var unread: Bool
    let hasAttachments: Bool
    let important: Bool
    /// Where Outlook on the web shows this message, to answer it there.
    let webLink: URL?
}

extension Mail: Decodable {
    private enum Key: String, CodingKey {
        case id, subject, bodyPreview, body, from, toRecipients, ccRecipients
        case receivedDateTime, isRead, hasAttachments, importance, webLink
    }

    private struct Body: Decodable {
        let contentType: String?
        let content: String?
    }

    private struct Recipient: Decodable {
        struct Address: Decodable {
            let name: String?
            let address: String?
        }
        let emailAddress: Address?

        var shown: String {
            let name = emailAddress?.name ?? ""
            return name.isEmpty ? emailAddress?.address ?? "" : name
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try c.decode(String.self, forKey: .id)
        subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? ""
        preview = try c.decodeIfPresent(String.self, forKey: .bodyPreview) ?? ""
        let body = try c.decodeIfPresent(Body.self, forKey: .body)
        self.body = body?.content ?? ""
        isHTML = body?.contentType?.lowercased() != "text"
        let from = try c.decodeIfPresent(Recipient.self, forKey: .from)
        fromName = from?.shown ?? ""
        fromAddress = from?.emailAddress?.address ?? ""
        to = (try c.decodeIfPresent([Recipient].self, forKey: .toRecipients) ?? []).map(\.shown)
        cc = (try c.decodeIfPresent([Recipient].self, forKey: .ccRecipients) ?? []).map(\.shown)
        received = (try c.decodeIfPresent(String.self, forKey: .receivedDateTime))
            .flatMap(Timestamp.parse)
        unread = !(try c.decodeIfPresent(Bool.self, forKey: .isRead) ?? true)
        hasAttachments = try c.decodeIfPresent(Bool.self, forKey: .hasAttachments) ?? false
        important = (try c.decodeIfPresent(String.self, forKey: .importance)) == "high"
        webLink = (try c.decodeIfPresent(String.self, forKey: .webLink)).flatMap(URL.init(string:))
    }
}

/// A file attached to an email, as `mail attachments` gives it, bytes and all.
struct MailAttachment: Decodable, Sendable {
    let name: String
    let contentType: String?
    let isInline: Bool?
    let contentBytes: String?
    /// What the body's `cid:` points at. squads-cli 0.7.12 leaves it out.
    let contentId: String?
}

/// The two halves of the inbox, as Outlook's Focused Inbox splits it.
enum MailFocus: String, Sendable {
    case focused, other
}

/// The Outlook mailbox, read only: one folder's latest messages at a time.
@MainActor
final class Mailbox: ObservableObject {
    @Published private(set) var folders: [MailFolder] = []
    /// The folder listed: the inbox's well-known name, or a folder id.
    @Published private(set) var folder = MailFolder.inbox
    /// Only the inbox is split. Every other folder lists all it holds.
    @Published private(set) var focus = MailFocus.focused
    @Published private(set) var messages: [Mail] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published var open: Mail.ID?
    /// Per message, the `data:` URL each `cid:` in its body stands for.
    @Published private(set) var inline: [Mail.ID: [String: String]] = [:]
    /// Unread among the newest messages of Focused, for the sidebar badge.
    @Published private(set) var unread = 0

    /// Whether the mail is on screen. Off screen, only the count is read.
    var onScreen = false {
        didSet {
            guard onScreen, !oldValue else { return }
            if messages.isEmpty, let kept = kept[key] { messages = kept }
            Task { await load() }
        }
    }

    /// The last list of each folder, and of each side of the inbox, so a
    /// switch shows something at once while the fresh one is fetched.
    private var kept: [String: [Mail]] = [:]
    private var key: String { Self.key(folder, focus) }

    private static func key(_ folder: String, _ focus: MailFocus) -> String {
        folder == MailFolder.inbox ? "\(folder)|\(focus.rawValue)" : folder
    }

    private(set) var loaded = false
    /// Read here and told to Outlook, which can still list them unread for a
    /// moment. A refresh in that moment would put the badge back.
    private var readHere: Set<Mail.ID> = []
    /// Bumped on every folder switch, so a list for the folder just left
    /// cannot land over the one just picked.
    private var asked = 0
    /// Bumped by `forget`, so nothing the last account asked for lands after it.
    private var epoch = 0
    private var watching: Task<Void, Never>?
    /// Only the chat list's fetch switches the window to signing in.
    var onSignedOut: (() -> Void)?

    nonisolated static let limit = 30

    var opened: Mail? { messages.first { $0.id == open } }

    /// What the folder menu lists: the inbox first, then every folder that
    /// holds anything. Outlook keeps a few empty system folders nobody opens.
    var shownFolders: [MailFolder] { Self.shown(folders) }

    nonisolated static func shown(_ folders: [MailFolder]) -> [MailFolder] {
        folders.filter(\.isInbox) + folders.filter { !$0.isInbox && $0.total > 0 }
    }

    var folderName: String {
        if folder == MailFolder.inbox { return folders.first(where: \.isInbox)?.name ?? "Inbox" }
        return folders.first { $0.id == folder }?.name ?? ""
    }

    private var showsFocused: Bool { folder == MailFolder.inbox && focus == .focused }

    /// Reads the mail again every minute: the list while it is on screen, the
    /// badge's count otherwise. Mail has no push: the watch socket only
    /// carries Teams.
    func watch() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if onScreen { await load() }
                // Only a list of Focused counts its unread, so any other view needs this.
                if !onScreen || !showsFocused { await count() }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func count() async {
        let account = epoch
        guard let fetched = try? await fetch(MailFolder.inbox, .focused), account == epoch,
              !onScreen || !showsFocused
        else { return }
        kept[Self.key(MailFolder.inbox, .focused)] = fetched
        unread = fetched.filter(\.unread).count
    }

    /// One list as the CLI gives it, with what was read here meanwhile.
    private func fetch(_ folder: String, _ focus: MailFocus) async throws -> [Mail] {
        var arguments = ["mail", "list", "--folder", folder, "--limit", String(Self.limit)]
        if folder == MailFolder.inbox { arguments += ["--focus", focus.rawValue] }
        var fetched = try await CLI.json([Mail].self, arguments)
        // Outlook has caught up with these, so they need no more correcting.
        readHere.subtract(fetched.filter { !$0.unread }.map(\.id))
        for at in fetched.indices where readHere.contains(fetched[at].id) {
            fetched[at].unread = false
        }
        return fetched
    }

    /// The badge for `unread`: nothing at zero, and "30+" when every message
    /// read was unread, since older ones may be too.
    nonisolated static func badge(_ unread: Int) -> String? {
        unread == 0 ? nil : unread >= limit ? "\(limit)+" : String(unread)
    }

    func stopWatching() {
        watching?.cancel()
        watching = nil
    }

    func load() async {
        let account = epoch
        async let names: Void = loadFolders()
        await refresh()
        await names
        // Read ahead, so the first switch to the other side is instant.
        if folder == MailFolder.inbox {
            let other: MailFocus = focus == .focused ? .other : .focused
            let otherKey = Self.key(MailFolder.inbox, other)
            if kept[otherKey] == nil, let fetched = try? await fetch(MailFolder.inbox, other),
               account == epoch {
                kept[otherKey] = fetched
            }
        }
    }

    func refresh() async {
        let ticket = asked
        let account = epoch
        let asking = key
        loading = true
        defer { if ticket == asked { loading = false } }
        do {
            let fetched = try await fetch(folder, focus)
            guard account == epoch else { return }
            kept[asking] = fetched
            guard ticket == asked else { return }
            messages = fetched
            if showsFocused { unread = fetched.filter(\.unread).count }
            error = nil
            loaded = true
        } catch {
            guard ticket == asked else { return }
            self.error = error.localizedDescription
            if CLI.saysSignedOut(error.localizedDescription) { onSignedOut?() }
        }
    }

    private func loadFolders() async {
        let account = epoch
        guard let fetched = try? await CLI.json([MailFolder].self, ["mail", "folders"]),
              account == epoch
        else { return }
        folders = fetched
    }

    func choose(_ next: String) {
        let next = folders.first { $0.id == next }?.isInbox == true ? MailFolder.inbox : next
        guard next != folder else { return }
        folder = next
        focus = .focused
        switched()
    }

    func choose(_ next: MailFocus) {
        guard next != focus else { return }
        focus = next
        switched()
    }

    private func switched() {
        asked += 1
        messages = kept[key] ?? []
        open = nil
        Task { await refresh() }
    }

    /// Shows a message and tells Outlook it was read, in the background.
    func show(_ id: Mail.ID) {
        open = id
        if let mail = messages.first(where: { $0.id == id }) { fetchInline(of: mail) }
        guard let at = messages.firstIndex(where: { $0.id == id }), messages[at].unread else { return }
        messages[at].unread = false
        readHere.insert(id)
        kept[key] = messages
        if showsFocused { unread = messages.filter(\.unread).count }
        // If Outlook never heard, the next list must show it unread again.
        Task { [weak self] in
            if (try? await CLI.run(["mail", "mark", id, "--read"])) == nil { self?.readHere.remove(id) }
        }
    }

    /// Images pasted into a mail are attachments its body points at by `cid:`.
    /// The bytes come from Graph, not a sender's server, so they show at once.
    private func fetchInline(of mail: Mail) {
        guard inline[mail.id] == nil, mail.isHTML, !MailPage.cids(in: mail.body).isEmpty else { return }
        inline[mail.id] = [:]
        Task {
            guard let files = try? await CLI.json(
                [MailAttachment].self, ["mail", "attachments", mail.id]
            ) else {
                inline[mail.id] = nil
                return
            }
            inline[mail.id] = MailPage.inlineImages(files, body: mail.body)
        }
    }

    func forget() {
        stopWatching()
        inline = [:]
        folders = []
        folder = MailFolder.inbox
        focus = .focused
        messages = []
        kept = [:]
        unread = 0
        error = nil
        open = nil
        loaded = false
        readHere = []
        asked += 1
        epoch += 1
        loading = false
    }

    /// The time on a row: the hour today, the weekday this week, the date
    /// before that.
    nonisolated static func stamp(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let style: Date.FormatStyle
        if calendar.isDate(date, inSameDayAs: now) {
            style = .dateTime.hour().minute()
        } else if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 6 {
            style = .dateTime.weekday(.abbreviated)
        } else if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            style = .dateTime.day().month(.abbreviated)
        } else {
            style = .dateTime.day().month(.abbreviated).year()
        }
        return date.formatted(style)
    }
}

/// Turns an email body into a page the reader can show safely. The sender
/// wrote this HTML, so it loads nothing on its own until you ask.
enum MailPage {
    struct Colours {
        let text: String
        let dim: String
        let link: String
    }

    static func page(for mail: Mail, colours: Colours, inline: [String: String] = [:]) -> String {
        var content = mail.isHTML ? stripHints(bodyContent(mail.body)) : plain(mail.body)
        for (cid, url) in inline {
            content = content.replacingOccurrences(of: "cid:\(cid)", with: url)
        }
        return """
        <!DOCTYPE html><html><head>
        <meta charset="utf-8">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <style>
        html, body { background: transparent !important; }
        body { color: \(colours.text) !important; font: 15px/1.5 -apple-system, sans-serif;
          margin: 0; padding: 12px 28px 48px; word-wrap: break-word; }
        * { color: inherit !important; background-color: transparent !important;
          border-color: \(colours.dim) !important; }
        a, a * { color: \(colours.link) !important; }
        img { max-width: 100% !important; height: auto !important; }
        table { max-width: 100% !important; }
        pre, code { white-space: pre-wrap; }
        pre.plain { font: inherit; margin: 0; }
        blockquote { margin-left: 0; padding-left: 12px; border-left: 2px solid \(colours.dim); }
        </style>
        </head><body>\(content)</body></html>
        """
    }

    private static let bodyTag = try! NSRegularExpression(
        pattern: #"<body[^>]*>([\s\S]*)</body>"#, options: .caseInsensitive
    )

    /// Only what is inside `<body>`: the head of a mail is where remote
    /// stylesheets and fonts live.
    static func bodyContent(_ html: String) -> String {
        let range = NSRange(html.startIndex..., in: html)
        guard let match = bodyTag.firstMatch(in: html, range: range),
              let inner = Range(match.range(at: 1), in: html)
        else { return html }
        return String(html[inner]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let hints = try! NSRegularExpression(
        pattern: #"<link\b[^>]*\brel\s*=\s*["']?\s*(?:dns-prefetch|preconnect|prefetch|prerender|preload|modulepreload)\b[^>]*>"#,
        options: .caseInsensitive
    )

    /// Resource hints reach a host without a request the blocker can see.
    static func stripHints(_ html: String) -> String {
        hints.stringByReplacingMatches(
            in: html, range: NSRange(html.startIndex..., in: html), withTemplate: ""
        )
    }

    private static let remote = try! NSRegularExpression(
        pattern: #"(?:(?<![\w-])(?:src|srcset|background|poster)\s*=\s*["']?|url\(\s*(?:["']|&quot;)?)\s*https?://"#,
        options: .caseInsensitive
    )

    /// Whether the page would load something from the network: an image, a
    /// background, a stylesheet's `url()`. A link does not count, it is not
    /// loaded until clicked.
    static func loadsRemote(_ mail: Mail) -> Bool {
        guard mail.isHTML else { return false }
        let html = bodyContent(mail.body)
        return remote.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) != nil
    }

    private static let cid = try! NSRegularExpression(pattern: #"cid:([^"'\s)>]+)"#)

    /// The distinct `cid:` targets a body points at, in order.
    static func cids(in html: String) -> [String] {
        var seen: [String] = []
        for match in cid.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range(at: 1), in: html) else { continue }
            let id = String(html[range])
            if !seen.contains(id) { seen.append(id) }
        }
        return seen
    }

    /// Which attachment each `cid:` means. By its content id when the CLI
    /// gives one; otherwise by name, which is how Outlook names pasted images
    /// (`image001.png@01DB…`), or as the only image when there is just one.
    static func inlineImages(_ files: [MailAttachment], body: String) -> [String: String] {
        let images = files.filter { $0.isInline == true && $0.contentBytes != nil }
        let wanted = cids(in: body)
        func url(_ file: MailAttachment) -> String {
            "data:\(file.contentType ?? "image/png");base64,\(file.contentBytes ?? "")"
        }
        var found: [String: String] = [:]
        for cid in wanted {
            // Two files with the same name could be either, so neither is guessed.
            let named = images.filter { cid.hasPrefix($0.name + "@") }
            let match = images.first {
                $0.contentId?.trimmingCharacters(in: CharacterSet(charactersIn: "<>")) == cid
            } ?? (named.count == 1 ? named[0] : nil)
            if let match { found[cid] = url(match) }
        }
        if found.isEmpty, wanted.count == 1, images.count == 1 { found[wanted[0]] = url(images[0]) }
        return found
    }

    static func plain(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return "<pre class=\"plain\">\(escaped)</pre>"
    }

    /// Every load from the network, which is how a sender learns you opened
    /// the mail.
    static let blockRemote = """
    [{"trigger": {"url-filter": "^https?:"}, "action": {"type": "block"}}]
    """
}
