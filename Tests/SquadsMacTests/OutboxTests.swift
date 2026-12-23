import Foundation
import Testing
@testable import SquadsMac

/// A sent message comes back from Teams as HTML, and the watch stream never
/// echoes it, so the copy on screen is matched against the fetched one by its
/// text. These are the shapes that has to survive.
@Suite("Outbox")
struct OutboxTests {
    @Test("plain text becomes one paragraph, escaped")
    func escapesOneLine() {
        #expect(RichText(plain: "a < b & c").html == "<p>a &lt; b &amp; c</p>")
    }

    @Test("a line break survives as a break, not as a space")
    func keepsLineBreaks() {
        #expect(RichText(plain: "one\ntwo").html == "<p>one<br />two</p>")
    }

    @Test("a blank line is still there once it is sent")
    func keepsBlankLines() {
        #expect(RichText(plain: "one\n\ntwo").html == "<p>one<br /><br />two</p>")
    }

    @Test("a URL goes out as a link, with the text around it kept")
    func linksAURL() {
        #expect(
            RichText(plain: "see https://example.com/a?b=1&c=2 now").html
                == "<p>see <a href=\"https://example.com/a?b=1&amp;c=2\">https://example.com/a?b=1&amp;c=2</a> now</p>"
        )
    }

    @Test("a bare domain goes out as a link too")
    func linksABareDomain() {
        #expect(
            RichText(plain: "on example.com").html
                == "<p>on <a href=\"http://example.com\">example.com</a></p>"
        )
    }

    @Test("a sent link comes back as a link run")
    func rendersASentLink() {
        let blocks = HTMLText.render(RichText(plain: "https://example.com").html)
        guard case .paragraph(let runs) = blocks.first?.kind else {
            Issue.record("no paragraph")
            return
        }
        #expect(runs == [.link("https://example.com", "https://example.com")])
    }

    @Test("nothing but whitespace makes no markup")
    func refusesEmpty() {
        #expect(RichText(plain: "  \n\n ").html.isEmpty)
    }

    /// The shape `chats messages` hands back for this exact text: Teams
    /// rewrites `<br />` and adds a carriage return of its own.
    @Test("the message Teams hands back matches the one that was typed")
    func matchesTheRoundTrip() {
        let typed = "html test line one\nline two & <b>literal</b>"
        let stored = "<p>html test line one<br>\r\nline two &amp; &lt;b&gt;literal&lt;/b&gt;</p>"
        #expect(Conversation.words(HTMLText.render(stored)) == Conversation.words(typed))
    }

    @Test("our own markup survives the trip back through the renderer")
    func matchesOwnMarkup() {
        let typed = "lunch at 12?\n\nor 13, tell me"
        let rendered = HTMLText.render(RichText(plain: typed).html)
        #expect(Conversation.words(rendered) == Conversation.words(typed))
    }

    /// A reply's HTML opens with the message it answers, and the copy on screen
    /// only ever held what was typed.
    @Test("a reply retires the copy of what was typed, not the quote with it")
    func matchesAReply() {
        let typed = "the kettle in the kitchen is fixed"
        let stored = """
        <blockquote itemscope itemtype="http://schema.skype.com/Reply"         itemid="1893466931442"><strong>Dev Halloran</strong>        <p>is anyone looking at the kettle</p></blockquote>        <p>the kettle in the kitchen is fixed</p>
        """
        let entry = Pending(chat: "19:x@thread.v2", text: typed, at: Date())
        let message = Message(
            id: "1893466931500",
            author: "Élise Varden",
            authorMRI: "8:orgid:00000000-0000-4000-8000-000000000001",
            at: Date(),
            blocks: HTMLText.render(stored),
            mine: true
        )
        #expect(Conversation.settled([entry], by: [message]) == [entry.id])
    }

    @Test("a different message does not match")
    func refusesAnotherMessage() {
        let rendered = HTMLText.render(RichText(plain: "lunch at 12?").html)
        #expect(Conversation.words(rendered) != Conversation.words("lunch at 13?"))
    }
}
