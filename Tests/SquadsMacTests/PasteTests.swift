import AppKit
import Testing
@testable import SquadsMac

/// ⌘V and Edit > Paste, asked the way AppKit asks. Calling `paste` alone
/// passes even when the menu has greyed it out.
@Suite("Pasting an image")
@MainActor
struct PasteTests {
    private let view = RichTextView(state: RichState())
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: .titled,
        backing: .buffered, defer: false
    )
    private let board = NSPasteboard(name: .init("squads-test-\(UUID().uuidString)"))

    init() {
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.makeFirstResponder(view)
        view.clipboard = board
        board.clearContents()
        board.setData(Drawing.png(4, 4), forType: .png)
    }

    @Test("⌘V hands the image over")
    func key() async throws {
        defer { board.releaseGlobally() }
        view.takesFiles = true
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "v",
            charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9
        ))
        #expect(view.performKeyEquivalent(with: event))
        try await Task.sleep(for: .milliseconds(300))
        #expect(view.content.pictures.count == 1)
    }

    private let image = #/<p><img src="cid:[^>]*></p>/#

    private func html(_ view: RichTextView) -> String {
        view.content.html.replacing(image, with: "[image]")
    }

    @Test("an image goes where the caret is, on a line of its own")
    func order() async {
        view.takesFiles = true
        view.load(RichText(plain: "salut test"))
        view.setSelectedRange(NSRange(location: 5, length: 1))
        await view.add([.bytes(Drawing.png(4, 4))])
        #expect(html(view) == "<p>salut</p>[image]<p>test</p>")
        view.insertText("then ", replacementRange: view.selectedRange())
        #expect(html(view) == "<p>salut</p>[image]<p>then test</p>")
        await view.add([.bytes(Drawing.png(4, 4))])
        #expect(html(view) == "<p>salut</p>[image]<p>then </p>[image]<p>test</p>")
    }

    @Test("an image alone is a message, and one in a list or by code stays whole")
    func places() async {
        view.takesFiles = true
        await view.add([.bytes(Drawing.png(4, 4))])
        #expect(html(view) == "[image]")
        #expect(!view.content.isEmpty)

        view.load(RichText(html: "<ul><li>a</li></ul>"))
        await view.add([.bytes(Drawing.png(4, 4))])
        #expect(view.content.html.contains(#/<ul><li>a<img src="cid:[^>]*></li></ul>/#))

        view.load(RichText(html: "<pre><code>a<br>b</code></pre><p>c</p>"))
        view.setSelectedRange(NSRange(location: 0, length: 0))
        await view.add([.bytes(Drawing.png(4, 4))])
        #expect(html(view) == "<pre><code>a<br>b</code></pre>[image]<p>c</p>")
        view.load(RichText(html: "<pre><code>a</code></pre>"))
        await view.add([.bytes(Drawing.png(4, 4))])
        #expect(html(view) == "<pre><code>a</code></pre>[image]")
    }

    @Test("an image can be cut and pasted somewhere else in the box")
    func cutAndPaste() async throws {
        view.takesFiles = true
        await view.add([.bytes(Drawing.png(4, 4))])
        view.insertText("after", replacementRange: view.selectedRange())
        view.setSelectedRange(NSRange(location: 0, length: 2))
        #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
        #expect(board.string(forType: .html)?.contains("cid:") == false)
        view.deleteBackward(nil)
        #expect(html(view) == "<p>after</p>")
        view.setSelectedRange(NSRange(location: 5, length: 0))
        #expect(view.readSelection(from: board))
        #expect(view.content.pictures.count == 1)
        #expect(view.content.html.contains("after<img src=\"cid:"))
    }

    @Test("a file that is not an image goes beside the words, and a fifth image nowhere")
    func files() async throws {
        view.takesFiles = true
        var beside: [URL] = []
        view.attach = { beside += $0 }
        let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).txt")
        let fake = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        for url in [file, fake] { try Data("hello".utf8).write(to: url) }
        await view.add([.file(file), .file(fake)])
        // A picture nobody can read is still a file.
        #expect(beside == [file, fake])
        #expect(view.content.pictures.isEmpty)
        await view.add(Array(repeating: .bytes(Drawing.png(4, 4)), count: 5))
        #expect(view.content.pictures.count == 4)
    }

    @Test("pasting over four images keeps the four that were copied")
    func pasteOverAll() async {
        defer { board.releaseGlobally() }
        view.takesFiles = true
        await view.add(Array(repeating: .bytes(Drawing.png(4, 4)), count: 4))
        view.setSelectedRange(NSRange(location: 0, length: view.string.utf16.count))
        #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
        #expect(view.readSelection(from: board))
        #expect(view.content.pictures.count == 4)
    }

    @Test("an image still being read does not land in the next chat")
    func movesOn() async {
        view.takesFiles = true
        let adding = Task { await view.add([.bytes(Drawing.png(4, 4))]) }
        // The add runs up to its read, then the chat changes.
        await Task.yield()
        view.moveOn()
        await adding.value
        #expect(view.content.pictures.isEmpty)
    }

    @Test("Paste is not greyed out in the menu")
    func menu() {
        defer { board.releaseGlobally() }
        view.takesFiles = true
        let menu = NSMenu()
        let item = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        item.target = view
        menu.addItem(item)
        menu.update()
        #expect(item.isEnabled)
    }
}
