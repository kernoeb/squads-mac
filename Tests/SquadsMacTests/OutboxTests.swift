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
        #expect(HTMLText.markup("a < b & c") == "<p>a &lt; b &amp; c</p>")
    }

    @Test("a line break survives as a break, not as a space")
    func keepsLineBreaks() {
        #expect(HTMLText.markup("one\ntwo") == "<p>one<br />two</p>")
    }

    @Test("a blank line starts a new paragraph")
    func splitsParagraphs() {
        #expect(HTMLText.markup("one\n\ntwo") == "<p>one</p><p>two</p>")
    }

    @Test("nothing but whitespace makes no markup")
    func refusesEmpty() {
        #expect(HTMLText.markup("  \n\n ").isEmpty)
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
        let rendered = HTMLText.render(HTMLText.markup(typed))
        #expect(Conversation.words(rendered) == Conversation.words(typed))
    }

    @Test("a different message does not match")
    func refusesAnotherMessage() {
        let rendered = HTMLText.render(HTMLText.markup("lunch at 12?"))
        #expect(Conversation.words(rendered) != Conversation.words("lunch at 13?"))
    }
}
