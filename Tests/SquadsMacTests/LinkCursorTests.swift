import AppKit
import Testing
@testable import SquadsMac

/// The rectangles the pointer turns into a hand over. They are measured from a
/// second layout of the same runs, so what matters is that they land on the
/// link and nowhere else.
/// On the main actor: TextKit is AppKit, and laying text out anywhere else
/// trips it.
@Suite("Link cursor")
@MainActor
struct LinkCursorTests {
    private let width: CGFloat = 400
    private let size: CGFloat = 13.5

    private func rects(_ runs: [Inline]) -> [NSRect] {
        LinkCursor.rects(runs, size: size, width: width)
    }

    @Test("a paragraph with no link is not tracked")
    func plainParagraph() {
        #expect(!LinkCursor.wanted(in: [.plain("nothing to click here")]))
        #expect(rects([.plain("nothing to click here")]).isEmpty)
    }

    /// A link the app will not open is not a link: no hand over it.
    @Test("a run pointing somewhere the window will not go is not tracked")
    func refusedScheme() {
        let runs: [Inline] = [.link("click", "javascript:alert(1)")]
        #expect(!LinkCursor.wanted(in: runs))
        #expect(rects(runs).isEmpty)
    }

    @Test("the rectangle sits on the link, not on the words before it")
    func rectFollowsTheRun() throws {
        let before = Inline.plain("Read this: ")
        let link = Inline.link("https://example.com/page", "https://example.com/page")

        let rect = try #require(rects([before, link]).first)

        // The text before it is not covered, and the link is.
        #expect(rect.minX > 0)
        #expect(rect.width > 0)
        #expect(rect.height > 0)
        #expect(rect.maxX <= width)
    }

    /// A long link wraps, and one rectangle for the whole run would cover the
    /// empty space at the end of the first line.
    @Test("a link that wraps gets a rectangle per line")
    func wrappedLink() {
        let long = String(repeating: "https://example.com/a-long-path/", count: 6)
        #expect(rects([.link(long, long)]).count > 1)
    }

    @Test("only the link is tracked, not the run after it")
    func stopsAtTheRun() throws {
        let link = Inline.link("https://example.com", "https://example.com")
        let after = Inline.plain(" and some words after it")

        let rect = try #require(rects([link, after]).first)
        let whole = try #require(rects([.link("https://example.com and some words after it",
                                              "https://example.com")]).first)

        #expect(rect.width < whole.width)
    }
}
