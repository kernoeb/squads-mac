import AppKit
import SwiftUI
import Testing

@testable import SquadsMac

/// The HTML of a message, into the box and back.
@Suite("Rich text")
struct RichTextTests {
    private func again(_ html: String) -> String { RichText(html: html).html }

    @Test("what the box writes, it reads back the same", arguments: [
        "<p>one<br />two<br /><br />three</p>",
        "<p>a <b>bold</b> <i>slanted</i> <u>under</u> <s>struck</s> <code>x &lt; y</code> word</p>",
        "<p><b><i>both</i></b></p>",
        "<ul><li>one</li><li>two<ul><li>deep</li></ul></li><li>three</li></ul>",
        "<ol><li>one</li><li>two<ul><li>dot</li></ul></li></ol><p>after</p>",
        #"<ol start="3"><li>three</li><li>four</li></ol>"#,
        "<ul><li>line<br />more</li></ul>",
        "<blockquote><p>card</p><ul><li>x</li></ul></blockquote><p>out</p>",
        "<h2>Title</h2><p>text</p>",
        "<pre><code>if a &lt; b {<br>    go()<br><br>}</code></pre>",
        #"<pre class="language-swift"><code>let a</code></pre><pre class="language-swift"><code>let b</code></pre>"#,
        #"<p>see <a href="https://widgets.example/a?b=1&amp;c=2">this <b></b>page</a></p>"#
            .replacingOccurrences(of: "<b></b>", with: ""),
        #"<p><span style="color:#ff0000">red</span> plain</p>"#,
        #"<p>before</p><table><tr><td style="padding:6px">a &amp; b</td></tr></table><p>after</p>"#,
    ])
    func roundTrip(_ html: String) {
        #expect(again(html) == html)
    }

    /// Line ends after every tag, a hard space for a blank line, and attributes
    /// of its own: what `chats messages` really hands back.
    @Test("the shapes Teams stores draw the same after an edit", arguments: [
        "<p>one<br>\r\n<br>\r\ntwo</p>",
        "<p>one</p>\r\n<p>&nbsp;</p>\r\n<p>two <strong>bold</strong></p>",
        "<ul>\r\n<li>one</li>\r\n<li>two\r\n<ul>\r\n<li>deep</li>\r\n</ul>\r\n</li>\r\n</ul>",
        "<ol>\r\n<li><p>one</p></li>\r\n<li><p>two</p></li>\r\n</ol>",
        #"<blockquote><p><span style="color:#D97757; font-size:20px">❋</span> <b style="font-size:18px">Claude Code</b></p><p>First.</p><p>&nbsp;</p><p><b>Then</b></p></blockquote>"#,
        #"<p><a href="https://widgets.example" itemtype="http://schema.skype.com/HyperLink" title="x">here</a></p>"#,
        #"<table style="border-collapse:collapse"><tbody><tr><td>a</td><td>b</td></tr></tbody></table>"#,
        #"<p>hi <img itemtype="http://schema.skype.com/Emoji" alt="🙂" src="https://x.test/e"></p>"#,
    ])
    func storedShapes(_ html: String) {
        #expect(HTMLText.render(again(html)) == HTMLText.render(html))
        #expect(again(again(html)) == again(html))
    }

    /// Sent to Teams and read back: it moves the line ends and nothing else.
    @Test("a message Teams stored opens as it was typed")
    func openedFromTeams() {
        let stored = "<p>one <b>bold</b> <b><i>both</i></b><br>\n<br>\nafter</p>\n<ul>\n<li>one</li><li>two\n<ul>\n"
            + "<li>deep</li></ul>\n</li></ul>\n<ol start=\"3\">\n<li>three</li></ol>\n<blockquote>\n<p>quoted</p>\n"
            + "</blockquote>\n<pre><code>if a {<br>    go()<br><br>}</code></pre>"
        #expect(again(stored) == "<p>one <b>bold</b> <b><i>both</i></b><br /><br />after</p>"
            + "<ul><li>one</li><li>two<ul><li>deep</li></ul></li></ul><ol start=\"3\"><li>three</li></ol>"
            + "<blockquote><p>quoted</p></blockquote><pre><code>if a {<br>    go()<br><br>}</code></pre>")
    }

    @Test("the quote is left to the CLI, and a picture keeps its place")
    func leavesOutWhatIsKept() {
        let quote = #"<blockquote itemscope itemtype="http://schema.skype.com/Reply" itemid="1">"#
            + #"<strong itemprop="mri">Ada</strong><p itemprop="preview">see you</p></blockquote>"#
        #expect(again(quote + "\r\n<p>yes</p>") == "<p>yes</p>")
        let picture = #"<p>look</p><p><img src="https://x.test/a.png"></p><p>here</p>"#
        #expect(again(picture) == picture)
    }

    @Test("a mention gets its @ back, or the edit would remove it")
    func mentions() {
        let span = #"<span itemtype="http://schema.skype.com/Mention" itemscope="" itemid="0">"#
        #expect(again("<p>hi \(span)Ada Fenwick</span>, ok?</p>") == "<p>hi @Ada Fenwick, ok?</p>")
        #expect(again("<p>\(span)@Ada</span></p>") == "<p>@Ada</p>")
    }

    @Test("a custom emoji goes back as the picture it is")
    func customEmoji() {
        let html = #"<p>ok <img itemtype="http://schema.skype.com/Emoji" alt="shipit" src="https://x.test/e"> now</p>"#
        #expect(again(html) == html)
    }

    @Test("spaces typed in a row are not lost, and a URL in code is no link")
    func spacesAndCode() {
        #expect(RichText(plain: "a  b").html == "<p>a \u{00A0}b</p>")
        #expect(again("<p><code>https://x.test</code></p>") == "<p><code>https://x.test</code></p>")
        #expect(RichText(plain: " \n\n ").html.isEmpty)
    }

    @Test("a row draws underline, strikethrough, and bold with italic")
    func rowsDrawTheRest() {
        var under = Tint(style: nil), struck = Tint(style: nil), both = Tint(style: nil)
        under.underline = true
        struck.strike = true
        both.bold = true
        both.italic = true
        #expect(HTMLText.render("<p><u>a</u><s>b</s><b><i>c</i></b>d</p>").map(\.kind)
            == [.paragraph([.tinted("a", under), .tinted("b", struck), .tinted("c", both), .plain("d")])])
    }
}

/// The commands, on the view itself, which needs no window.
@Suite("Message box")
@MainActor
struct RichTextViewTests {
    @MainActor private final class Host: NSObject, NSTextViewDelegate {
        let undo = UndoManager()
        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        func textViewDidChangeSelection(_ note: Notification) { (note.object as? RichTextView)?.follow() }
    }

    private let host: Host
    private let state: RichState
    private let view: RichTextView

    init() {
        host = Host()
        state = RichState()
        view = RichTextView(state: state)
        view.setFrameSize(NSSize(width: 400, height: 200))
        view.allowsUndo = true
        view.delegate = host
        view.load(RichText())
    }

    private func type(_ text: String) {
        for character in text {
            if character == "\n" { view.breakLine() } else {
                view.insertText(String(character), replacementRange: view.selectedRange())
            }
        }
    }

    private func select(_ words: String) {
        view.setSelectedRange((view.string as NSString).range(of: words))
    }

    private var html: String { view.content.html }

    @Test("bold on a selection, then off")
    func boldSelection() {
        type("one two")
        select("two")
        view.toggle(\.bold)
        #expect(html == "<p>one <b>two</b></p>")
        #expect(state.format.bold)
        view.toggle(\.bold)
        #expect(html == "<p>one two</p>")
    }

    @Test("bold with nothing selected is for what comes next")
    func boldTyping() {
        type("a ")
        view.toggle(\.bold)
        type("b")
        view.toggle(\.bold)
        type(" c")
        #expect(html == "<p>a <b>b</b> c</p>")
    }

    @Test("a dash and a space starts a list, and an empty item ends it")
    func dashList() {
        type("- one\ntwo\n\nafter")
        #expect(html == "<ul><li>one</li><li>two</li></ul><p>after</p>")
    }

    @Test("a number, a quote and a box of code start the same way")
    func otherShorthands() {
        type("3. three\nfour")
        #expect(html == #"<ol start="3"><li>three</li><li>four</li></ol>"#)
        view.load(RichText())
        type("> said\n\nout")
        #expect(html == "<blockquote><p>said</p></blockquote><p>out</p>")
        view.load(RichText())
        type("```a\n- b")
        #expect(html == "<pre><code>a<br>- b</code></pre>")
    }

    @Test("backquotes and stars format what is between them")
    func inlineShorthands() {
        type("run `ls -l` *now* ok")
        #expect(html == "<p>run <code>ls -l</code> <b>now</b> ok</p>")
        view.load(RichText())
        type("2 * 3 ** 4 and a-b - c")
        #expect(html == "<p>2 * 3 ** 4 and a-b - c</p>")
    }

    /// AppKit hands the style of a deleted character to the next one typed.
    @Test("emptying the box forgets the style of what was in it", arguments: ["*a*", "`a`"])
    func forgetsDeletedStyle(_ typed: String) {
        type(typed)
        view.deleteBackward(nil)
        #expect(view.string.isEmpty)
        #expect(state.format == RichFormat())
        type("b")
        #expect(html == "<p>b</p>")
        #expect(state.format == RichFormat())

        // The same for an accent, which is composed before it is typed.
        view.load(RichText())
        type(typed)
        view.deleteBackward(nil)
        view.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        view.insertText("é", replacementRange: view.markedRange())
        #expect(html == "<p>é</p>")
    }

    @Test("a deleted bold letter leaves what follows as the text before it")
    func forgetsMidLine() {
        type("x *a*")
        view.deleteBackward(nil)
        type("b")
        #expect(html == "<p>x b</p>")
    }

    @Test("Return goes on with a list or code, and sends anywhere else")
    func returnKey() {
        type("- a")
        #expect(view.continueBlock())
        type("b")
        #expect(html == "<ul><li>a</li><li>b</li></ul>")
        // From an empty item it leaves the list, and the next one sends.
        #expect(view.continueBlock())
        #expect(view.continueBlock())
        #expect(!view.continueBlock())
        #expect(html == "<ul><li>a</li><li>b</li></ul>")

        view.load(RichText())
        type("```a")
        #expect(view.continueBlock())
        type("b")
        #expect(html == "<pre><code>a<br>b</code></pre>")
        view.load(RichText(html: "<blockquote><p>said</p></blockquote>"))
        #expect(!view.continueBlock())
    }

    @Test("one star is bold and one underscore is italic, as in Teams", arguments: [
        ("*a*", "<p><b>a</b></p>"), ("_a_", "<p><i>a</i></p>"), ("**a**", "<p>**a**</p>"),
        ("say *two words* (_now_) ok", "<p>say <b>two words</b> (<i>now</i>) ok</p>"),
        ("*_a_*", "<p><b><i>a</i></b></p>"), ("_*a*_", "<p><b><i>a</i></b></p>"),
        ("2*3*4 and 2 * 3 * 4", "<p>2*3*4 and 2 * 3 * 4</p>"),
        ("~a~ and *~b~*", "<p><s>a</s> and <b><s>b</s></b></p>"), ("~/a and ~/b", "<p>~/a and ~/b</p>"),
        ("see [the *new* page](widgets.example/a?b=1&c=2) now",
         #"<p>see <a href="https://widgets.example/a?b=1&amp;c=2">the </a><a href="https://widgets.example/a?b=1&amp;c=2"><b>new</b></a><a href="https://widgets.example/a?b=1&amp;c=2"> page</a> now</p>"#),
        ("[x](javascript:alert)", "<p>[x](javascript:alert)</p>"), ("a[0](b c)", "<p>a[0](b c)</p>"),
        ("# One\ntext", "<h1>One</h1><p>text</p>"), ("### Three", "<h3>Three</h3>"),
        ("#### x #tag", "<p>#### x #tag</p>"),
        ("snake_case_name __init__", "<p>snake_case_name __init__</p>"),
    ])
    func singleMarks(_ typed: String, _ expected: String) {
        type(typed)
        #expect(html == expected)
    }

    @Test("undo takes a list back to the dash")
    func undoList() {
        type("- ")
        #expect(state.block.kind == .bullet)
        host.undo.undo()
        #expect(view.string == "- ")
        #expect(!html.contains("<li>"))
    }

    @Test("Tab nests an item, but not under nothing")
    func nesting() {
        type("- one")
        #expect(view.indent(1))
        #expect(html == "<ul><li>one</li></ul>")
        type("\ntwo")
        #expect(view.indent(1))
        #expect(html == "<ul><li>one<ul><li>two</li></ul></li></ul>")
        #expect(view.indent(-1))
        #expect(html == "<ul><li>one</li><li>two</li></ul>")
        view.load(RichText(plain: "x"))
        #expect(!view.indent(1))
    }

    @Test("Backspace at the start of an item takes the marker, then joins the lines")
    func backspace() {
        type("- one\ntwo")
        view.setSelectedRange((view.string as NSString).range(of: "two"))
        view.setSelectedRange(NSRange(location: view.selectedRange().location, length: 0))
        view.deleteBackward(nil)
        #expect(html == "<ul><li>one</li></ul><p>two</p>")
        view.deleteBackward(nil)
        #expect(html == "<ul><li>onetwo</li></ul>")
    }

    @Test("the list button covers every selected line, and takes them back")
    func listButton() {
        type("one\ntwo")
        view.selectAll(nil)
        view.toggle(.numbered(1))
        #expect(html == "<ol><li>one</li><li>two</li></ol>")
        view.toggle(.bullet)
        #expect(html == "<ul><li>one</li><li>two</li></ul>")
        view.toggle(.bullet)
        #expect(html == "<p>one<br />two</p>")
    }

    @Test("the right arrow steps out of a box of code, once or twice")
    func rightOutOfCodeBlock() {
        for presses in 1...2 {
            view.load(RichText())
            type("```a")
            for _ in 0..<presses { view.moveRight(nil) }
            #expect(!state.block.isCode)
            type("after")
            #expect(html == "<pre><code>a</code></pre><p>after</p>")
        }
    }

    @Test("the arrows still move inside code, and into what follows it")
    func arrowsInsideCode() {
        view.load(RichText(html: "<pre><code>ab<br>cd</code></pre>"))
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.moveRight(nil)
        view.moveRight(nil)
        #expect(view.selectedRange().location == 3)
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.moveDown(nil)
        #expect(html == "<pre><code>ab<br>cd</code></pre>")
        #expect(state.block.isCode)
        view.moveDown(nil)
        type("x")
        #expect(html == "<pre><code>ab<br>cd</code></pre><p>x</p>")

        view.load(RichText(html: "<pre><code>a</code></pre><p>b</p>"))
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.moveRight(nil)
        #expect(view.string == "a\nb")
        #expect(!state.block.isCode)
    }

    @Test("an empty box of code can be left too")
    func leavesEmptyCode() {
        type("```")
        view.moveRight(nil)
        #expect(view.content == RichText())
    }

    @Test("the right arrow steps out of inline code")
    func rightOutOfInlineCode() {
        view.toggle(\.code)
        type("ls")
        view.moveRight(nil)
        type(" now")
        #expect(html == "<p><code>ls</code> now</p>")
        // In the middle of the message, it steps out before it moves.
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.moveRight(nil)
        #expect(view.selectedRange().location == 2)
        type("!")
        #expect(html == "<p><code>ls</code>! now</p>")
    }

    @Test("a link on a selection, then changed, then removed")
    func links() {
        type("see this")
        select("this")
        view.startLink()
        view.finishLink("widgets.example/a?b=1&c=2")
        #expect(html == #"<p>see <a href="https://widgets.example/a?b=1&amp;c=2">this</a></p>"#)
        view.setSelectedRange(NSRange(location: 6, length: 0))
        view.startLink()
        #expect(state.linking == "https://widgets.example/a?b=1&c=2")
        view.finishLink("")
        #expect(html == "<p>see this</p>")
        #expect(state.linking == nil)
    }

    @Test("typing after a link does not make it longer")
    func afterALink() {
        view.load(RichText(html: #"<p><a href="https://widgets.example">here</a></p>"#))
        type(" now")
        #expect(html == #"<p><a href="https://widgets.example">here</a> now</p>"#)
    }

    @Test("an address no message may carry is refused")
    func addresses() {
        #expect(RichTextView.address("javascript:alert(1)") == nil)
        #expect(RichTextView.address("file:///etc/passwd") == nil)
        #expect(RichTextView.address("ada@widgets.example") == "mailto:ada@widgets.example")
        #expect(RichTextView.address("localhost:8080/x") == "https://localhost:8080/x")
    }

    @Test("a copy keeps its formatting here, and a page's own is left behind")
    func pasteboard() {
        let board = NSPasteboard(name: .init("squads-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        view.load(RichText(html: "<p>a <b>b</b></p>"))
        view.selectAll(nil)
        #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
        #expect(board.string(forType: .string)?.trimmingCharacters(in: .newlines) == "a b")
        view.load(RichText(plain: "x "))
        #expect(view.readSelection(from: board))
        #expect(html == "<p>x a <b>b</b></p>")

        board.clearContents()
        board.setString("<h1>big</h1>", forType: .html)
        board.setString("big", forType: .string)
        view.load(RichText())
        #expect(view.readSelection(from: board))
        #expect(html == "<p>big</p>")

        board.clearContents()
        board.setString("https://widgets.example", forType: .string)
        view.selectAll(nil)
        #expect(view.readSelection(from: board))
        #expect(html == #"<p><a href="https://widgets.example">big</a></p>"#)
    }

    private func copy(_ words: String, to board: NSPasteboard) {
        select(words)
        #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
    }

    @Test("a copy pasted in code is its words, not its HTML")
    func pasteInCode() {
        let board = NSPasteboard(name: .init("squads-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        view.load(RichText(html: "<p>a <b>b</b></p>"))
        copy("a b", to: board)
        view.load(RichText())
        type("```")
        #expect(view.readSelection(from: board))
        #expect(html == "<pre><code>a b</code></pre>")
    }

    @Test("a copy keeps the spaces and line breaks at its ends")
    func pasteKeepsEdges() {
        let board = NSPasteboard(name: .init("squads-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        view.load(RichText(plain: "one two\nthree"))
        copy(" two", to: board)
        view.load(RichText(plain: "one"))
        #expect(view.readSelection(from: board))
        #expect(view.string == "one two")
        view.load(RichText(plain: "one two\nthree"))
        copy("\n", to: board)
        view.load(RichText(plain: "one"))
        #expect(view.readSelection(from: board))
        #expect(view.string == "one\n")
    }

    @Test("words pasted at the start of a list item leave it an item")
    func pasteInList() {
        let board = NSPasteboard(name: .init("squads-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        view.load(RichText(html: "<p>a <b>b</b></p>"))
        copy("a b", to: board)
        view.load(RichText())
        type("- ")
        #expect(view.readSelection(from: board))
        #expect(html == "<ul><li>a <b>b</b></li></ul>")
    }

    @Test("Backspace and Shift-Return inside a box of code do not split it")
    func editInsideCode() {
        view.load(RichText(html: "<pre><code>a<br><br>b</code></pre>"))
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.breakLine()
        #expect(html == "<pre><code>a<br><br><br>b</code></pre>")
        view.deleteBackward(nil)
        view.deleteBackward(nil)
        #expect(html == "<pre><code>a<br>b</code></pre>")
    }

    @Test("a table and a soft line break survive the code button")
    func codeOverATable() {
        let table = "<table><tr><td>a</td></tr></table>"
        view.load(RichText(html: "<p>top</p>\(table)"))
        view.selectAll(nil)
        view.toggle(.newCode)
        #expect(html == "<pre><code>top</code></pre>\(table)")
        view.load(RichText(html: "<ul><li>one<br>two</li></ul>"))
        view.toggle(.newCode)
        #expect(html == "<pre><code>one<br>two</code></pre>")
    }

    @Test("a link in three styles is one link")
    func wholeLink() {
        view.load(RichText(html: #"<p><a href="https://widgets.example">a<b>b</b><i>c</i></a></p>"#))
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.startLink()
        view.finishLink("")
        #expect(html == "<p>a<b>b</b><i>c</i></p>")
    }

    @Test("a link asked for in one message does not land in the next")
    func linkAfterALoad() {
        view.load(RichText(plain: "one two"))
        select("two")
        view.startLink()
        view.load(RichText(plain: "another message"))
        #expect(state.linking == nil)
        view.finishLink("https://widgets.example")
        #expect(html == "<p>another message</p>")
    }

    @Test("stars and backquotes typed in inline code stay as they are")
    func shorthandInCode() {
        view.toggle(\.code)
        type("x *2*")
        #expect(html == "<p><code>x *2*</code></p>")
    }

    @Test("an address pasted over an address replaces it")
    func pasteOverAnAddress() {
        let board = NSPasteboard(name: .init("squads-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("https://new.example", forType: .string)
        type("https://old.example")
        view.selectAll(nil)
        #expect(view.readSelection(from: board))
        #expect(html == #"<p><a href="https://new.example">https://new.example</a></p>"#)
    }

    @Test("correcting the address of a sent link corrects where it goes")
    func editAnAddress() {
        let sent = #"<p>see <a href="https://widgets.example/a?b=1&amp;c=2">https://widgets.example/a?b=1&amp;c=2</a></p>"#
        view.load(RichText(html: sent))
        #expect(html == sent)
        type("3")
        #expect(html == sent.replacingOccurrences(of: "c=2", with: "c=23"))
    }

    @Test("a blank line before a list or a box of code is sent")
    func blankLineBeforeABlock() {
        type("hello\n\n- one")
        #expect(HTMLText.render(html).map(\.kind)
            == [.paragraph([.plain("hello")]), .gap, .bullet([.plain("one")])])
        #expect(RichText(html: html).plain == "hello\n\none")
        view.load(RichText(html: "<ul><li>one</li></ul><p><br></p><pre><code>a</code></pre>"))
        #expect(HTMLText.render(html).map(\.kind) == [.bullet([.plain("one")]), .gap, .code("a")])
    }

    @Test("smart quotes and dashes leave code alone")
    func smartQuotes() {
        view.load(RichText(html: "<p>a -- b <code>c -- d</code></p><pre><code>e -- f</code></pre>"))
        func kept(_ dash: Int, from start: Int) -> Bool {
            let range = NSRange(location: dash - start, length: 2)
            let result = NSTextCheckingResult.dashCheckingResult(range: range, replacementString: "\u{2014}")
            return !view.outsideCode([result], from: start).isEmpty
        }
        #expect(kept(2, from: 0))
        #expect(!kept(9, from: 0))
        #expect((view.string as NSString).substring(with: NSRange(location: 16, length: 2)) == "--")
        #expect(!kept(16, from: 14))
    }

    @Test("a table is one character, and typing beside it does not break it")
    func tables() {
        let table = "<table><tr><td>a</td></tr></table>"
        view.load(RichText(html: "<p>top</p>\(table)<p>end</p>"))
        type("!")
        #expect(html == "<p>top</p>\(table)<p>end!</p>")
    }

    /// The two are laid out by different code, SwiftUI and TextKit, and only
    /// share their numbers.
    @Test("a message is as tall in the box as in the chat", arguments: [
        "<p>one line<br>two<br>a long line that has to wrap because the box is not that wide, is it</p>",
        "<p>one<br><br>two</p>", "<pre><code>mdr</code></pre>", "<blockquote><p>card</p></blockquote>", "<p>run <code>ls</code> now</p>", "<p><code>ls</code></p>",
        "<ul><li><code>ls</code></li><li>x</li></ul>",
        "<p>hi</p><pre><code>a<br>b</code></pre><p>after</p>",
        "<ul><li>one<ul><li>deep</li></ul></li></ul><ol><li>first</li></ol>",
        "<p>top</p><blockquote><p>quoted</p><pre><code>a</code></pre></blockquote><p>after</p>",
        "<h1>One</h1><h2>Two</h2><h3>Three</h3><p>text</p>",
    ])
    func sameHeight(_ html: String) throws {
        view.isVerticallyResizable = false
        view.setFrameSize(NSSize(width: 300, height: 400))
        view.load(RichText(html: html))
        let container = try #require(view.textContainer)
        let row = NSHostingController(rootView: VStack(alignment: .leading, spacing: BlockMetrics.gap) {
            ForEach(HTMLText.render(html)) { BlockView(block: $0, theme: .dark, album: []) }
        }.frame(width: 300, alignment: .leading))
        let height = row.sizeThatFits(in: NSSize(width: 300, height: 10_000)).height
        view.layoutManager?.ensureLayout(for: container)
        let used = try #require(view.layoutManager).usedRect(for: container)
        #expect(abs(used.height - height) <= 0.5, "box \(used), row \(height)")
    }

    @Test("code does not move when a word is typed after it")
    func codeStaysPut() throws {
        let layout = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        func place() -> (CGFloat, CGFloat) {
            layout.ensureLayout(for: container)
            return (layout.location(forGlyphAt: 0).y, layout.usedRect(for: container).height)
        }
        type("`a`")
        let alone = place()
        type(" b")
        #expect(place() == alone)
    }

    @Test("a row knows how deep a list item is")
    func rowDepth() {
        #expect(HTMLText.render("<ul><li>a<ol><li>b</li></ol></li><li>c</li></ul>").map(\.level) == [0, 1, 0])
    }
}
