import Foundation
import Testing

@testable import SquadsMac

/// Editing your own messages: what goes in the box, which ones can be edited,
/// and what the row says while Teams is being told.
@Suite("Editing")
struct EditTests {
    private static let quote = #"<blockquote itemscope itemtype="http://schema.skype.com/Reply" itemid="1">"#
        + #"<strong itemprop="mri">Ada Fenwick</strong><p itemprop="preview">see you</p></blockquote>"#
    private static let picture = #"<img src="https://eu-api.asm.skype.com/v1/objects/0-weu-d1-abc/views/imgo">"#

    @Test("a message with words can be edited, formatted or not")
    func editable() {
        for html in ["<p>hi</p>", "<p><b>bold</b></p>", "<ul><li>x</li></ul>", "<pre>x</pre>",
                     Self.quote + "<p>yes</p>", "<blockquote><p>card</p></blockquote>"] {
            #expect(RichText.editable(html))
        }
    }

    @Test("a clip, a picture or nothing at all cannot", arguments: [
        #"<p>clip</p><video src="https://widgets.example/v"></video>"#,
        #"<p>clip</p><AUDIO src="https://widgets.example/a"></AUDIO>"#,
        "<p>\(picture)</p>", quote, "",
    ])
    func notEditable(_ html: String) {
        #expect(!RichText.editable(html))
    }

    private func fetched(_ id: String, from: String = "me", type: String = "RichText/Html",
                         edited: String = "0") throws -> Message {
        let json = #"{"id":"\#(id)","from":"\#(from)","content":"<p>hi</p>","messageType":"\#(type)","#
            + #""properties":{"edittime":\#(edited)}}"#
        return Conversation.convert(
            try JSONDecoder().decode(FetchedMessage.self, from: Data(json.utf8)), me: "me"
        )
    }

    @Test("the up arrow takes your last message that can be edited")
    func picksTheLast() throws {
        let messages = [
            try fetched("1"), try fetched("2"), try fetched("3", from: "someone"),
            try fetched("4", type: "Event/Call"),
        ]
        #expect(Conversation.lastEditable(in: messages) == "2")
        #expect(Conversation.lastEditable(in: Array(messages.suffix(2))) == nil)
    }

    @Test("a fetched message still says it was edited")
    func fetchedEdit() throws {
        #expect(try !fetched("1").edited)
        #expect(try fetched("1", edited: "1893466931442").edited)
        #expect(try fetched("1", edited: #""1893466931442""#).edited)
    }

    @Test("new words keep the quote above and the picture below")
    func rewritesInPlace() {
        let before = message(Self.quote + "<p>old</p><p>\(Self.picture)</p>")
        let after = Conversation.rewritten(before, as: "<p>new<br /><br /><b>words</b></p>")
        #expect(after.blocks == HTMLText.render(
            Self.quote + "<p>new</p><p>&nbsp;</p><p><b>words</b></p>" + Self.picture
        ))
        #expect(after.blocks.map(\.id) == Array(0..<after.blocks.count))
        #expect(after.edited)
        #expect(after.editable == "<p>new<br /><br /><b>words</b></p>")
    }

    @Test("an image stays between the words it was sent between")
    func keepsPicturePlace() {
        let html = "<p>before</p><p>\(Self.picture)</p><p>after</p>"
        let box = RichText(html: html)
        #expect(box.html == html)
        #expect(box.sentPictures == [Self.picture])
        let edited = html.replacingOccurrences(of: "after", with: "later")
        #expect(Conversation.rewritten(message(html), as: edited).blocks == HTMLText.render(edited))
    }

    @Test("an image taken out of the box leaves the row, and the quote stays")
    func removesPicture() {
        let before = message(Self.quote + "<p>old</p><p>\(Self.picture)</p>")
        #expect(Conversation.rewritten(before, as: "<p>old</p>", removing: true).blocks
            == HTMLText.render(Self.quote + "<p>old</p>"))
    }

    @Test("a quote you typed is a card, even when it opens in bold")
    func rewritesATypedQuote() {
        let html = "<blockquote><p><b>Title</b></p><p>said</p></blockquote>"
        let after = Conversation.rewritten(message(html), as: "<p>new</p>")
        #expect(after.blocks == HTMLText.render("<p>new</p>"))
        #expect(Conversation.ownWords(HTMLText.render(html)) == "Title said")
    }

    @Test("the echo of your own edit changes nothing")
    func echoIsNotASecondEdit() throws {
        let after = Conversation.rewritten(message("<p>old</p>"), as: "<p>new words</p>")
        let line = #"{"event":"message_update","chat_id":"19:kettle@thread.v2","message_id":"1893537901424","#
            + #""from":"Ada","from_mri":"me","content":"new words","content_html":"<p>new words</p>"}"#
        guard case .messageUpdate(let post) = try #require(StreamEvent.decode(line)) else {
            throw CocoaError(.coderInvalidValue)
        }
        #expect(Conversation.updated(after, by: post) == after)
        // From your phone instead: the next edit starts from the new words.
        #expect(Conversation.updated(message("<p>old</p>"), by: post).editable == "<p>new words</p>")
    }

    /// Bold added on your phone: the words are the same, and the row still changes.
    @Test("an update that only changes the formatting is drawn")
    func drawsFormattingUpdate() throws {
        let line = #"{"event":"message_update","chat_id":"19:kettle@thread.v2","message_id":"1893537901424","#
            + #""from":"Ada","from_mri":"me","content":"old","content_html":"<p><b>old</b></p>"}"#
        guard case .messageUpdate(let post) = try #require(StreamEvent.decode(line)) else {
            throw CocoaError(.coderInvalidValue)
        }
        let after = Conversation.updated(message("<p>old</p>"), by: post)
        #expect(after.blocks == HTMLText.render("<p><b>old</b></p>"))
        #expect(!after.edited)
    }

    private func message(_ html: String) -> Message {
        Message(
            id: "1893537901424", author: "Ada", authorMRI: "me", at: Date(timeIntervalSince1970: 0),
            blocks: HTMLText.render(html), mine: true, editable: html
        )
    }
}
