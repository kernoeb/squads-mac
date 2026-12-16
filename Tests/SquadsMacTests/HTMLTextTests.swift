import Foundation
import Testing
@testable import SquadsMac

/// The HTML has the shape `squads-cli chats messages` prints. The chat behind
/// it is invented.
@Suite("HTML rendering")
struct HTMLTextTests {
    private struct Fetched: Decodable {
        let id: String
        let content: String?
        let imDisplayName: String?
    }

    private var messages: [Fetched] {
        let data = Data(Fixtures.text("chat-messages.json").utf8)
        return (try? JSONDecoder().decode([Fetched].self, from: data)) ?? []
    }

    @Test("paragraphs and inline styles")
    func rendersInlineStyles() {
        let blocks = HTMLText.render("<p>plain <b>bold</b> <i>italic</i> <code>code</code></p>")
        #expect(blocks.count == 1)
        #expect(blocks[0].kind == .paragraph([
            .plain("plain "), .bold("bold"), .plain(" "), .italic("italic"),
            .plain(" "), .code("code"),
        ]))
    }

    @Test("strong and em are the same as b and i")
    func treatsSynonyms() {
        let a = HTMLText.render("<p><strong>x</strong><em>y</em></p>")
        let b = HTMLText.render("<p><b>x</b><i>y</i></p>")
        #expect(a.map(\.kind) == b.map(\.kind))
    }

    @Test("a break starts a new block")
    func breaksParagraph() {
        let blocks = HTMLText.render("<p>one<br>two</p>")
        #expect(blocks.map(\.kind) == [.paragraph([.plain("one")]), .paragraph([.plain("two")])])
    }

    @Test("a link keeps its text and its href")
    func rendersLink() {
        let blocks = HTMLText.render(#"<p>see <a href="https://x.test/a">Jira</a></p>"#)
        #expect(blocks[0].kind == .paragraph([.plain("see "), .link("Jira", "https://x.test/a")]))
    }

    @Test("list items become bullets")
    func rendersList() {
        let blocks = HTMLText.render("<ul><li>one</li><li>two</li></ul>")
        #expect(blocks.map(\.kind) == [.bullet([.plain("one")]), .bullet([.plain("two")])])
    }

    @Test("an ordered list keeps its numbers, around a nested one too")
    func rendersNumberedList() {
        let blocks = HTMLText.render(
            "<ol start=\"3\"><li>a<br>more</li><li>b<ul><li>in</li></ul></li><li>c</li></ol>"
        )
        #expect(blocks.map(\.kind) == [
            .numbered(3, [.plain("a")]), .numbered(nil, [.plain("more")]),
            .numbered(4, [.plain("b")]), .bullet([.plain("in")]), .numbered(5, [.plain("c")]),
        ])
    }

    @Test("a table keeps its rows, its header and the styles in its cells")
    func rendersTable() {
        let blocks = HTMLText.render("""
        <p>before</p><table><tbody>
        <tr><td style="background-color:#f0f0f0"><b>Shelf</b></td><td style="background-color:#f0f0f0"><b>Jars</b></td></tr>
        <tr><td>Top</td><td><code>12</code></td></tr>
        <tr><td colspan="2">none</td></tr><tr><td>short</td></tr>
        </tbody></table><p>after</p>
        """)
        #expect(blocks.count == 3)
        guard case .table(let rows) = blocks[1].kind else {
            Issue.record("not a table: \(blocks.map(\.kind))")
            return
        }
        #expect(rows.map(\.count) == [2, 2, 2, 2])
        #expect(rows.map { $0[0].header } == [true, false, false, false])
        #expect(rows[0][1].blocks.map(\.kind) == [.paragraph([.bold("Jars")])])
        #expect(rows[1][1].blocks.map(\.kind) == [.paragraph([.code("12")])])
        #expect(Conversation.ownWords(blocks).hasPrefix("before Shelf Jars Top 12 none"))
    }

    @Test("a th is a bold header, and no cell can claim a million columns")
    func boundsTable() {
        let blocks = HTMLText.render(#"<table><tr><th colspan="1000000">x</th></tr></table>"#)
        guard case .table(let rows) = blocks.first?.kind else {
            Issue.record("not a table")
            return
        }
        #expect(rows[0].count == 20)
        #expect(rows[0][0].header)
        #expect(rows[0][0].blocks.map(\.kind) == [.paragraph([.bold("x")])])
    }

    @Test("a code block keeps its line breaks and its indentation")
    func rendersCodeBlock() {
        let blocks = HTMLText.render(
            "<pre><code>if a &lt; b {<br>&nbsp;&nbsp;go()\n}</code></pre><p>after</p>"
        )
        #expect(blocks.map(\.kind) == [.code("if a < b {\n  go()\n}"), .paragraph([.plain("after")])])
    }

    @Test("a blank line shows between two blocks, once, and never at either end")
    func keepsGaps() {
        let blank = "<p>&nbsp;</p>"
        let blocks = HTMLText.render("\(blank)<p>a</p>\(blank)\(blank)<p>b<br><br>c</p>\(blank)")
        #expect(blocks.map(\.kind) == [
            .paragraph([.plain("a")]), .gap, .paragraph([.plain("b")]), .gap, .paragraph([.plain("c")]),
        ])
    }

    @Test("a heading is bold and larger, and the text after it is neither")
    func rendersHeading() {
        let blocks = HTMLText.render("<h1>Big</h1><p>small</p>")
        #expect(blocks.map(\.kind) == [
            .paragraph([.tinted("Big", Tint(style: "font-size:20px", bold: true))]),
            .paragraph([.plain("small")]),
        ])
    }

    @Test("long columns share the width the short ones leave")
    func sharesTableWidth() {
        #expect(TableLayout.widths(natural: [80, 90], in: 400) == [80, 90])
        #expect(TableLayout.widths(natural: [80, 900, 700], in: 480) == [80, 200, 200])
    }

    @Test("entities decode, and a leading nbsp-only paragraph disappears")
    func decodesEntities() {
        let blocks = HTMLText.render("<p>&nbsp;</p><p>a &amp; b &lt;c&gt; &quot;d&quot; &#233; &#x41;</p>")
        #expect(blocks.map(\.kind) == [.paragraph([.plain("a & b <c> \"d\" é A")])])
    }

    @Test("a reply quote keeps its author and its text")
    func rendersReplyQuote() throws {
        let html = try #require(messages.first { $0.id == "1893508293922" }?.content)
        let blocks = HTMLText.render(html)
        guard case .quote(let author, let quoted) = blocks.first?.kind else {
            Issue.record("first block is not a quote")
            return
        }
        #expect(author == "Ada Fenwick")
        #expect(quoted.count == 1)
        #expect(quoted[0].kind == .paragraph([
            .plain("I think Cleo mentioned a difficulty score, or something like it, "
                + "but I am not sure"),
        ]))
        // The reply itself follows the quote.
        #expect(blocks.count == 2)
    }

    @Test("a forwarded quote has no author")
    func rendersForwardQuote() {
        let blocks = HTMLText.render(
            #"<p>hi</p><blockquote itemtype="http://schema.skype.com/Forward"><p>fwd</p></blockquote>"#
        )
        #expect(blocks.map(\.kind) == [
            .paragraph([.plain("hi")]),
            .quote("", [HTMLBlock(id: 0, kind: .paragraph([.plain("fwd")]))]),
        ])
    }

    @Test("a blockquote that quotes nobody is a card, drawn at full size")
    func rendersCard() throws {
        let html = try #require(messages.first { $0.id == "1893478206051" }?.content)
        let blocks = HTMLText.render(html)
        guard case .card(let inner) = blocks.first?.kind else {
            Issue.record("first block is not a card: \(blocks.map(\.kind))")
            return
        }
        #expect(blocks.count == 1)
        #expect(inner.first?.kind == .paragraph([
            .tinted("❋", Tint(style: "color:#D97757; font-size:20px")),
            .plain(" "),
            .tinted("Claude Code", Tint(style: "font-size:18px", bold: true)),
        ]))
        #expect(inner.last?.kind == .paragraph([
            .tinted("sent with squads-cli", Tint(style: "color:#8b8b8b; font-size:12px")),
        ]))
    }

    @Test("a span's colour and size reach the text, and close with the span")
    func rendersTint() {
        let blocks = HTMLText.render(
            #"<p>a <span style="background-color:#fff;color:rgb(229, 57, 53)">red <b>bold</b></span> b</p>"#
        )
        let red = Tint(style: "color:#E53935")
        #expect(blocks[0].kind == .paragraph([
            .plain("a "), .tinted("red ", red), .tinted("bold", Tint(red, bold: true)), .plain(" b"),
        ]))
    }

    @Test("an emoji image becomes its character, a real one a picture")
    func rendersImages() {
        let emoji = HTMLText.render(
            #"<p>ok <span><img itemtype="http://schema.skype.com/Emoji" alt="🙂"></span></p>"#
        )
        #expect(emoji[0].kind == .paragraph([.plain("ok 🙂")]))

        let sourceless = HTMLText.render(
            #"<p><img itemtype="http://schema.skype.com/AMSImage" alt="image" width="421"></p>"#
        )
        #expect(sourceless[0].kind == .paragraph([.attachment("image")]))
    }

    @Test("a picture with no alt still shows something")
    func rendersUnlabelledImage() {
        #expect(HTMLText.render("<p><img src=x></p>")[0].kind == .paragraph([.attachment("image")]))
    }

    @Test("an image on a Teams host becomes a block of its own, with its size")
    func rendersPicture() throws {
        let html = #"<p>before<img src="https://eu-api.asm.skype.com/v1/objects/0-weu-d3-abc/views/imgo" "#
            + #"itemtype="http://schema.skype.com/AMSImage" width="622.5" height="250" alt="graph">after</p>"#
        let blocks = HTMLText.render(html)
        guard case .image(let picture) = blocks[1].kind else {
            Issue.record("second block is not a picture: \(blocks.map(\.kind))")
            return
        }
        #expect(blocks[0].kind == .paragraph([.plain("before")]))
        #expect(blocks[2].kind == .paragraph([.plain("after")]))
        #expect(picture.alt == "graph")
        #expect(picture.width == 622.5)
        #expect(picture.height == 250)
        // The bytes a cached file holds are decided by the object and the view.
        #expect(picture.key == "0-weu-d3-abc-views-imgo")
    }

    /// The fetch carries the account's token, so a message must not be able to
    /// point it at a host of its choosing.
    @Test("an image from anywhere but Teams is never fetched")
    func refusesForeignImageHost() {
        for src in [
            "https://evil.test/pixel.png",
            "http://eu-api.asm.skype.com/v1/objects/0-weu-d3-abc/views/imgo",
            "https://eu-api.asm.skype.com.evil.test/v1/objects/a/views/imgo",
        ] {
            let blocks = HTMLText.render("<p><img src=\"\(src)\" alt=\"x\"></p>")
            #expect(blocks.map(\.kind) == [.paragraph([.attachment("x")])], "fetched \(src)")
        }
    }

    /// The declared size is what holds a picture's place before its bytes
    /// arrive. Every picture in the fixture carries one, but a live chat also
    /// has images pasted by clients that declare nothing, so both paths have
    /// to work.
    @Test("fixture pictures declare a size, and the shape without one still renders")
    func readsPictureSizes() {
        let pictures = messages.flatMap { message in
            HTMLText.render(message.content ?? "").compactMap { block -> Picture? in
                guard case .image(let picture) = block.kind else { return nil }
                return picture
            }
        }
        #expect(pictures.count >= 5)
        #expect(pictures.allSatisfy { ($0.width ?? 0) > 0 && ($0.height ?? 0) > 0 })

        let bare = HTMLText.render(
            #"<p><img itemscope="" itemtype="http://schema.skype.com/AMSImage" "#
                + #"itemid="https://eu-api.asm.skype.com/v1/objects/0-weu-d5-abc" "#
                + #"src="https://eu-api.asm.skype.com/v1/objects/0-weu-d5-abc/views/imgpsh_fullsize_anim" "#
                + #"alt="cc"></p>"#
        )
        guard case .image(let unsized) = bare.first?.kind else {
            Issue.record("not a picture: \(bare.map(\.kind))")
            return
        }
        #expect(unsized.width == nil)
        #expect(unsized.height == nil)
    }

    @Test("a picture is also found on the itemid some messages carry instead")
    func readsPictureFromItemID() {
        let blocks = HTMLText.render(
            #"<p><img itemid="https://eu-api.asm.skype.com/v1/objects/0-frca-d5-ab/views/imgo"></p>"#
        )
        guard case .image(let picture) = blocks.first?.kind else {
            Issue.record("not a picture")
            return
        }
        #expect(picture.alt == "image")
    }

    @Test("a link opens only what a message has business carrying")
    func readsLinkDestination() {
        let opens = { (href: String) in
            Inline.link("x", href).destination?.absoluteString
        }
        #expect(opens("https://x.test/a?b=1") == "https://x.test/a?b=1")
        #expect(opens("mailto:someone@x.test") == "mailto:someone@x.test")
        #expect(opens("javascript:alert(1)") == nil)
        #expect(opens("file:///etc/passwd") == nil)
        #expect(opens("not a url at all") == nil)
        // A space in a pasted URL is not a reason to leave it dead.
        #expect(opens("https://x.test/a b") == "https://x.test/a%20b")
        #expect(Inline.plain("x").destination == nil)
    }

    @Test("a stray angle bracket is not a tag")
    func toleratesLooseText() {
        #expect(HTMLText.render("<p>a < b</p>")[0].kind == .paragraph([.plain("a < b")]))
    }

    /// Whatever else changes, nothing that reaches the screen may still be markup.
    @Test("no message in the fixture leaves tags or entities on screen")
    func rendersEveryMessage() throws {
        #expect(messages.count >= 10)
        for message in messages {
            for run in runs(HTMLText.render(message.content ?? "")) {
                #expect(!run.body.contains("<"), "tag left in \(message.id): \(run.body)")
                #expect(!run.body.contains("&nbsp;"), "entity left in \(message.id)")
                #expect(!run.body.isEmpty, "empty run in \(message.id)")
            }
        }
    }

    @Test("plain text from the event stream becomes one block a line")
    func wrapsPlainText() {
        #expect(HTMLText.plain("one\n\ntwo").map(\.kind) == [
            .paragraph([.plain("one")]), .paragraph([.plain("two")]),
        ])
    }

    private func runs(_ blocks: [HTMLBlock]) -> [Inline] {
        blocks.flatMap { block -> [Inline] in
            switch block.kind {
            case .paragraph(let runs), .bullet(let runs), .numbered(_, let runs): return runs
            case .table(let rows): return rows.joined().flatMap { self.runs($0.blocks) }
            case .code(let source): return [.code(source)]
            case .quote(_, let quoted), .card(let quoted): return self.runs(quoted)
            case .image, .gap: return []
            }
        }
    }
}

private extension Tint {
    init(style: String, bold: Bool) {
        self.init(style: style)
        self.bold = bold
    }

    init(_ tint: Tint, bold: Bool) {
        self = tint
        self.bold = bold
    }
}
