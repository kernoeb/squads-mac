import Foundation
import Testing
@testable import SquadsMac

/// What `mail list` and `mail folders` give, and how a body becomes a page
/// that loads nothing on its own.
@Suite("Mail")
struct MailTests {
    private var mails: [Mail] {
        let data = Data(Fixtures.text("mail-list.json").utf8)
        return (try? JSONDecoder().decode([Mail].self, from: data)) ?? []
    }

    private var folders: [MailFolder] {
        let data = Data(Fixtures.text("mail-folders.json").utf8)
        return (try? JSONDecoder().decode([MailFolder].self, from: data)) ?? []
    }

    @Test("a message keeps its sender, recipients, flags and link")
    func decodes() throws {
        let mail = try #require(mails.first)
        #expect(mail.fromName == "Widget Shop")
        #expect(mail.fromAddress == "orders@example.com")
        #expect(mail.to == ["Test User"])
        #expect(mail.cc == ["team@example.org"])
        #expect(mail.unread)
        #expect(mail.important)
        #expect(mail.hasAttachments)
        #expect(mail.isHTML)
        #expect(mail.received == Timestamp.parse("2026-12-14T09:30:00Z"))
        #expect(mail.webLink?.host == "outlook.office365.com")
        let plain = try #require(mails.last)
        #expect(!plain.isHTML)
        #expect(!plain.unread)
        #expect(plain.webLink == nil)
    }

    @Test("the inbox is found by its name in the mailbox's language, and empty folders are left out")
    func findsInbox() {
        #expect(Mailbox.shown(folders).map(\.name) == ["Boîte de réception", "Archive", "Éléments envoyés"])
    }

    @Test("the page keeps only the body and drops what the head would load")
    func keepsBody() throws {
        let mail = try #require(mails.first)
        let body = MailPage.bodyContent(mail.body)
        #expect(body.hasPrefix("<p>Your widgets"))
        #expect(!body.contains("a.css"))
    }

    @Test("a remote image is noticed, a link is not")
    func noticesRemote() throws {
        #expect(MailPage.loadsRemote(try #require(mails.first)))
        let linkOnly = try JSONDecoder().decode(
            Mail.self,
            from: Data(#"{"id":"x","body":{"contentType":"html","content":"<a href=\"https://example.com\">here</a> <img src=\"data:image/png;base64,AA==\">"}}"#.utf8)
        )
        #expect(!MailPage.loadsRemote(linkOnly))
        let styled = try JSONDecoder().decode(
            Mail.self,
            from: Data(#"{"id":"y","body":{"contentType":"html","content":"<td style=\"background: url(&quot;https://example.com/bg.png&quot;)\">"}}"#.utf8)
        )
        #expect(MailPage.loadsRemote(styled))
    }

    @Test("resource hints are removed, other links stay")
    func stripsHints() {
        let html = #"<link rel="dns-prefetch" href="//track.example.com"><link rel=preconnect href="https://x.example.com"><a href="https://example.com">x</a>"#
        #expect(MailPage.stripHints(html) == #"<a href="https://example.com">x</a>"#)
    }

    @Test("a plain text body is escaped, not read as HTML")
    func escapesPlain() throws {
        let page = MailPage.page(
            for: try #require(mails.last), colours: .init(text: "#000000", dim: "#777777", link: "#0000FF")
        )
        #expect(page.contains("Plain &lt;text&gt; &amp; more"))
    }

    private func file(_ name: String, id: String? = nil, inline: Bool = true) -> MailAttachment {
        MailAttachment(name: name, contentType: "image/png", isInline: inline, contentBytes: "AA==", contentId: id)
    }

    @Test("an inline image is matched by its content id, then by its name")
    func matchesInline() {
        let body = #"<img src="cid:0f0e-fake"><img src="cid:image001.png@01DB0000.00000000"><img src="cid:0f0e-fake">"#
        #expect(MailPage.cids(in: body) == ["0f0e-fake", "image001.png@01DB0000.00000000"])
        let found = MailPage.inlineImages(
            [file("logo.png", id: "<0f0e-fake>"), file("image001.png"), file("report.pdf", inline: false)],
            body: body
        )
        #expect(found.count == 2)
        #expect(found["0f0e-fake"] == "data:image/png;base64,AA==")
    }

    @Test("with no content id, a lone image is the lone cid, and two are not guessed")
    func lonelyInline() {
        let one = #"<img src="cid:d78c-fake">"#
        #expect(MailPage.inlineImages([file("image.png")], body: one).keys.sorted() == ["d78c-fake"])
        let two = #"<img src="cid:a-fake"><img src="cid:b-fake">"#
        #expect(MailPage.inlineImages([file("x.png"), file("y.png")], body: two).isEmpty)
    }

    @Test("the page shows the image where the cid was")
    func swapsCid() throws {
        let mail = try JSONDecoder().decode(
            Mail.self, from: Data(#"{"id":"z","body":{"contentType":"html","content":"<img src=\"cid:d78c-fake\">"}}"#.utf8)
        )
        let page = MailPage.page(
            for: mail, colours: .init(text: "#000000", dim: "#777777", link: "#0000FF"),
            inline: ["d78c-fake": "data:image/png;base64,AA=="]
        )
        #expect(page.contains(#"<img src="data:image/png;base64,AA==">"#))
    }

    @Test("the mail badge is empty at zero and open-ended when every message read is unread")
    func badges() {
        #expect(Mailbox.badge(0) == nil)
        #expect(Mailbox.badge(4) == "4")
        #expect(Mailbox.badge(Mailbox.limit) == "\(Mailbox.limit)+")
    }

    @Test("a row shows the hour today, the weekday this week, the date before")
    func stamps() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(Timestamp.parse("2026-12-14T17:00:00Z"))
        let today = Mailbox.stamp(now.addingTimeInterval(-3600), now: now, calendar: calendar)
        let week = Mailbox.stamp(now.addingTimeInterval(-3 * 86400), now: now, calendar: calendar)
        let older = Mailbox.stamp(now.addingTimeInterval(-30 * 86400), now: now, calendar: calendar)
        #expect(today.contains(":"))
        #expect(!week.contains(":") && week.count <= 5)
        #expect(older.contains("14") || older.contains("Nov"))
    }
}
