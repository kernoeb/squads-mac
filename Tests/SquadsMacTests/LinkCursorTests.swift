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

    @Test("inline code gets a box per line, clear of the text around it")
    func boxesCode() {
        let runs: [Inline] = [.plain("open ("), .code("shelf.csv"), .plain(") now")]
        let boxes = LinkCursor.codeBoxes(runs, size: size, width: width)
        #expect(boxes.count == 1)
        #expect(boxes.allSatisfy { $0.width > 60 && $0.height < 18 })
        #expect(LinkCursor.codeBoxes(runs, size: size, width: 60).count >= 1)
        #expect(LinkCursor.codeBoxes([.plain("none")], size: size, width: width).isEmpty)
        #expect(Inline.spaced(runs).map(\.run.body).joined() == "open (shelf.csv) now")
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
/// The rectangles are cached, and the cache is what went wrong first: a row
/// the lazy list handed to another message kept the old one's links.
@Suite("Link cursor cache")
@MainActor
struct LinkCursorCacheTests {
    private let link = Inline.link("https://example.com", "https://example.com")

    private func measured(_ runs: [Inline], width: CGFloat = 400) -> LinkCursor.Measured {
        let measured = LinkCursor.Measured()
        measured.width = width
        measured.measure(runs: runs, size: 13.5)
        return measured
    }

    @Test("a row handed another message measures it again")
    func recycledRow() {
        let measured = measured([.plain("a link at the start: "), link])
        let first = measured.rectsForTesting

        measured.measure(runs: [link, .plain(" and nothing after")], size: 13.5)

        #expect(measured.rectsForTesting != first)
    }

    /// An edit rewrites the blocks of a message already on screen.
    @Test("a message edited under the pointer measures again")
    func editedMessage() {
        let measured = measured([link])
        let before = measured.rectsForTesting

        measured.measure(runs: [.plain("no link any more")], size: 13.5)

        #expect(before.isEmpty == false)
        #expect(measured.rectsForTesting.isEmpty)
    }

    @Test("the same message at the same width is not measured twice")
    func stableRow() {
        let runs: [Inline] = [.plain("read "), link]
        let measured = measured(runs)
        let first = measured.rectsForTesting

        measured.measure(runs: runs, size: 13.5)

        #expect(measured.rectsForTesting == first)
    }

    @Test("a resized window measures again")
    func resized() {
        let runs: [Inline] = [.plain("read "), link]
        let measured = measured(runs, width: 400)
        let wide = measured.rectsForTesting

        measured.width = 120
        measured.measure(runs: runs, size: 13.5)

        #expect(measured.rectsForTesting != wide)
    }
}
