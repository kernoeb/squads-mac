import Foundation
import Testing
@testable import SquadsMac

@Suite("Shared emails")
struct EmailTests {
    @Test("the headers are decoded, folded encoded words included")
    func readsHeaders() throws {
        let email = try #require(EML.parse(Data(Fixtures.text("shared-email.eml").utf8)))
        #expect(email.subject == "Point sur la fonctionnalité décembre")
        #expect(email.from == "Élise Varden")
        #expect(email.date == ISO8601DateFormatter().date(from: "2031-03-04T13:43:27Z"))
    }

    @Test("the preview is the plain text, up to the quoted message")
    func previewsPlainText() throws {
        let email = try #require(EML.parse(Data(Fixtures.text("shared-email.eml").utf8)))
        #expect(email.preview == "Bonjour À tous, Une ligne très longue qui est coupée en deux.")
    }

    @Test("a message with only HTML previews its text without tags")
    func previewsHTML() throws {
        let raw = """
        From: bruno.test@example.com
        Subject: Hello
        Content-Type: text/html; charset=utf-8
        Content-Transfer-Encoding: base64

        \(Data("<p>Salut &amp; merci</p><p>Bruno</p>".utf8).base64EncodedString())
        """
        let email = try #require(EML.parse(Data(raw.utf8)))
        #expect(email.from == "bruno.test@example.com")
        #expect(email.preview == "Salut & merci Bruno")
    }

    @Test("a style block over several lines is left out of the text")
    func dropsMultilineStyle() {
        let html = "<style>\np.Mso { margin: 0 }\n</style><p>Salut</p>"
        #expect(EML.tidy(EML.stripped(html)) == "Salut")
    }

    @Test("the whole text keeps the quoted message, without inline pictures or runs of blank lines")
    func keepsWholeText() throws {
        let email = try #require(EML.parse(Data(Fixtures.text("shared-email.eml").utf8)))
        #expect(email.body.hasPrefix("Bonjour À tous,\n\nUne ligne très"))
        #expect(email.body.hasSuffix("De : Bruno Test\nAncien message."))
        #expect(EML.tidy("Salut  \n[cid:image001.png@01D]\n\n\n\nBruno\n\n") == "Salut\n\nBruno")
    }

    @Test("bytes that are not a message give nothing")
    func rejectsGarbage() {
        #expect(EML.parse(Data()) == nil)
    }
}
