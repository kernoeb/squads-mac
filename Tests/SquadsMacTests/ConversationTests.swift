import Foundation
import Testing
@testable import SquadsMac

/// What `chats messages --format json` carries besides the text: the shared
/// documents, and the matching a sent message goes through on its way back.
@Suite("Conversation")
struct ConversationTests {
    private var fetched: [FetchedMessage] {
        let data = Data(Fixtures.text("chat-messages.json").utf8)
        return (try? JSONDecoder().decode([FetchedMessage].self, from: data)) ?? []
    }

    @Test("a shared document becomes an attachment of its message")
    func readsFiles() throws {
        let raw = try #require(fetched.first { $0.id == "1893466931442" })
        let message = Conversation.convert(raw, me: nil)
        #expect(message.files.map(\.name) == ["widget-handbook.pdf", "widget-sizes.xlsx"])
        #expect(message.files.map(\.kind) == ["pdf", "xlsx"])
        // The download is handed a URL, which spares the CLI a scan of the chat.
        #expect(message.files[0].source.hasSuffix("IQDt7fakeShareIdvalue00000"))
        // Teams leaves `fileInfo` off some attachments; the object URL stands in.
        #expect(message.files[1].source.hasSuffix("widget-sizes.xlsx"))
    }

    @Test("a message with nothing attached has no attachments")
    func readsMessageWithoutFiles() throws {
        #expect(fetched.count >= 10)
        let plain = fetched.filter { ($0.properties?.files ?? []).isEmpty }
        #expect(!plain.isEmpty)
        #expect(plain.allSatisfy { Conversation.convert($0, me: nil).files.isEmpty })
    }

    /// The name and the id both come out of the message, and both are joined
    /// onto a path. `appending(path:)` resolves nothing it is handed.
    @Test("an attachment cannot name a file outside the download folder")
    func refusesEscapingFileNames() {
        #expect(!Conversation.safe("../../../../etc/passwd").contains("/"))
        #expect(!Conversation.safe("../../../../etc/passwd").hasPrefix("."))
        #expect(Conversation.safe("notes:draft") == "notes-draft")
        #expect(Conversation.safe("..") == "file")
        #expect(Conversation.safe("") == "file")
        // An ordinary name is left alone, dot and all.
        #expect(Conversation.safe("widget-handbook.pdf") == "widget-handbook.pdf")
    }

    @Test("the message you sent retires the copy on screen")
    func settlesOwnMessage() {
        let sent = Date()
        let pending = Pending(text: "lunch at 12?", at: sent)
        let echo = message(id: "1", text: "lunch at 12?", at: sent.addingTimeInterval(1), mine: true)
        #expect(Conversation.settled([pending], by: [echo]) == [pending.id])
    }

    /// The echo arrives with the same words as a message someone else sent, or
    /// as one of yours from last week. Neither is the copy on screen.
    @Test("only a recent message of your own settles anything")
    func refusesTheWrongMatch() {
        let sent = Date()
        let pending = Pending(text: "ok", at: sent)
        let theirs = message(id: "1", text: "ok", at: sent, mine: false)
        let old = message(id: "2", text: "ok", at: sent.addingTimeInterval(-3600), mine: true)
        #expect(Conversation.settled([pending], by: [theirs, old]).isEmpty)
    }

    @Test("one echo retires one copy, not both of two identical ones")
    func settlesOneCopyAtATime() {
        let sent = Date()
        let first = Pending(text: "ping", at: sent)
        let second = Pending(text: "ping", at: sent)
        let echo = message(id: "1", text: "ping", at: sent, mine: true)
        #expect(Conversation.settled([first, second], by: [echo]) == [first.id])
    }

    @Test("a message that failed to send is never retired")
    func keepsFailedCopy() {
        let sent = Date()
        var failed = Pending(text: "ping", at: sent)
        failed.failure = "no network"
        let echo = message(id: "1", text: "ping", at: sent, mine: true)
        #expect(Conversation.settled([failed], by: [echo]).isEmpty)
    }

    /// The stream strips the HTML, so the echo is plain text where the fetched
    /// copy is markup. Both have to match what was typed.
    @Test("both shapes of the same message match the copy on screen")
    func settlesEitherShape() {
        let typed = "one\ntwo"
        let sent = Date()
        let pending = Pending(text: typed, at: sent)
        let streamed = message(id: "1", text: typed, at: sent, mine: true)
        var stored = streamed
        stored.blocks = HTMLText.render(RichText(plain: typed).html)
        #expect(Conversation.settled([pending], by: [streamed]) == [pending.id])
        #expect(Conversation.settled([pending], by: [stored]) == [pending.id])
    }

    @Test("consecutive lines from one person group under one header")
    func groupsOneAuthor() {
        let start = Date()
        let first = message(id: "1", text: "one", at: start, mine: false)
        let second = message(id: "2", text: "two", at: start.addingTimeInterval(30), mine: false)
        #expect(Message.heads(first, after: nil))
        #expect(!Message.heads(second, after: first))
    }

    @Test("a new author, a long pause or a new day starts a group")
    func breaksGroup() {
        let start = Date()
        let first = message(id: "1", text: "one", at: start, mine: false)

        var other = message(id: "2", text: "two", at: start.addingTimeInterval(30), mine: false)
        other.authorMRI = "8:orgid:00000000-0000-4000-8000-000000000002"
        #expect(Message.heads(other, after: first))

        let later = message(
            id: "3", text: "three", at: start.addingTimeInterval(Message.groupGap + 1), mine: false
        )
        #expect(Message.heads(later, after: first))

        let tomorrow = message(
            id: "4", text: "four", at: start.addingTimeInterval(24 * 3600), mine: false
        )
        #expect(Message.heads(tomorrow, after: first))
    }

    /// A message written just before midnight and one just after are minutes
    /// apart but belong to different days.
    @Test("a group never runs across midnight")
    func breaksGroupAtMidnight() {
        var parts = Calendar.current.dateComponents(
            [.year, .month, .day], from: Date()
        )
        parts.hour = 23
        parts.minute = 59
        guard let night = Calendar.current.date(from: parts) else {
            Issue.record("no date")
            return
        }
        let last = message(id: "1", text: "night", at: night, mine: false)
        let next = message(id: "2", text: "morning", at: night.addingTimeInterval(120), mine: false)
        #expect(Message.heads(next, after: last))
    }

    /// A background refresh replaces the list under a chat that is already on
    /// screen, so anything the push stream put there in the meantime has to
    /// survive it.
    @Test("a message pushed while the refresh was in flight is kept")
    func mergeKeepsALateMessage() {
        let start = Date()
        let fetched = [
            message(id: "1", text: "one", at: start, mine: false),
            message(id: "2", text: "two", at: start.addingTimeInterval(10), mine: false),
        ]
        let pushed = message(id: "3", text: "three", at: start.addingTimeInterval(20), mine: false)
        let merged = Conversation.merged(fetched, with: fetched + [pushed])
        #expect(merged.map(\.id) == ["1", "2", "3"])
    }

    @Test("a message the refresh carries is not shown twice")
    func mergeDropsTheDuplicate() {
        let start = Date()
        let pushed = message(id: "2", text: "two", at: start.addingTimeInterval(10), mine: false)
        let fetched = [message(id: "1", text: "one", at: start, mine: false), pushed]
        let merged = Conversation.merged(fetched, with: [fetched[0], pushed])
        #expect(merged.map(\.id) == ["1", "2"])
    }

    /// The window holds the newest sixty, so what scrolled off the top of the
    /// fetch is gone. Only what is newer than the fetch is a straggler.
    @Test("a refresh drops what fell out of its window")
    func mergeDropsWhatLeftTheWindow() {
        let start = Date()
        let old = message(id: "0", text: "old", at: start.addingTimeInterval(-600), mine: false)
        let fetched = [message(id: "1", text: "one", at: start, mine: false)]
        #expect(Conversation.merged(fetched, with: [old] + fetched).map(\.id) == ["1"])
    }

    @Test("a refresh that comes back empty leaves the screen alone")
    func mergeKeepsScreenOnEmptyFetch() {
        let shown = [message(id: "1", text: "one", at: Date(), mine: false)]
        #expect(Conversation.merged([], with: shown).map(\.id) == ["1"])
        #expect(Conversation.merged([], with: []).isEmpty)
    }

    /// Opening a chat paints its cache first. A message that landed while you
    /// were reading somewhere else has to be in there, or the chat draws as it
    /// was before it arrived and the message drops in when the fetch lands.
    @Test("a message for a chat off screen goes into that chat's cache")
    @MainActor
    func cachesWhatArrivesElsewhere() {
        let elsewhere = "19:b@thread.v2"
        let model = Conversation()
        model.cache[elsewhere] = [message(id: "1893466931442", text: "before", at: Date(), mine: false)]

        model.apply(.message(post(chat: elsewhere, id: "1893466931500", text: "after")))
        #expect(model.cache[elsewhere]?.map(\.id) == ["1893466931442", "1893466931500"])

        // The same message twice, once on the socket and once on a reconnect.
        model.apply(.message(post(chat: elsewhere, id: "1893466931500", text: "after")))
        #expect(model.cache[elsewhere]?.count == 2)
    }

    /// A delete arrives as an emptied message of its own, not only as an update.
    /// Appending that puts the row back a moment after it was taken away, and
    /// the update behind it takes it away again: the message blinks.
    @Test("an emptied message takes the row out rather than putting one back")
    @MainActor
    func takesADeleteOutOfTheCache() {
        let elsewhere = "19:b@thread.v2"
        let model = Conversation()
        model.cache[elsewhere] = [
            message(id: "1893466931442", text: "before", at: Date(), mine: false),
            message(id: "1893466931500", text: "gone soon", at: Date(), mine: true),
        ]

        var emptied = post(chat: elsewhere, id: "1893466931500", text: "")
        emptied.html = ""
        model.apply(.message(emptied))

        #expect(model.cache[elsewhere]?.map(\.id) == ["1893466931442"])
    }

    /// One message is not a conversation: a cache holding nothing else would
    /// paint a chat of one line before the fetch filled it in.
    @Test("a chat never read is not cached from one message")
    @MainActor
    func leavesAnUnreadChatAlone() {
        let model = Conversation()
        model.apply(.message(post(chat: "19:c@thread.v2", id: "1893466931500", text: "hello")))
        #expect(model.cache.isEmpty)
    }

    private func post(chat: String, id: String, text: String) -> StreamEvent.Post {
        StreamEvent.Post(
            chat: chat,
            id: id,
            from: "Someone",
            fromMRI: "8:orgid:00000000-0000-4000-8000-000000000002",
            at: Timestamp.inMessageID(id) ?? Date(),
            text: text,
            html: "<p>\(text)</p>"
        )
    }

    /// The list is lazy: a row is made when the reader scrolls to it, which can
    /// be long after the array its place came from. Looking the neighbour up by
    /// that place read past the end of a list a delete had since shortened.
    @Test("each line carries its own heading, so no row looks the list up again")
    @MainActor
    func pairsEachMessageWithItsHeading() {
        let now = Date(timeIntervalSince1970: 1_000)
        let rows = [
            message(id: "1", text: "first", at: now, mine: true),
            message(id: "2", text: "same breath", at: now.addingTimeInterval(5), mine: true),
        ]

        let lines = Message.lines(rows)

        #expect(lines.map(\.id) == ["1", "2"])
        // The first of a run heads it; one from the same author moments later
        // does not.
        #expect(lines.first?.heads == true)
        #expect(lines.last?.heads == false)
        // And nothing at all is safe to ask for.
        #expect(Message.lines([]).isEmpty)
    }

    @Test("a message Teams has deleted is not a row")
    func dropsATombstone() throws {
        // Deleting empties the message and stamps the time; it stays in the
        // thread. Shaped after a real one, with the ids made up.
        let json = """
        {"id": "1789380493215", "content": "", "from": "8:orgid:1",
         "imDisplayName": "Someone",
         "composeTime": "2026-09-14T10:08:13.2150000Z",
         "properties": {"edittime": 0, "files": null, "emotions": null,
                        "deletetime": 1789380496796, "systemdelete": false}}
        """

        let raw = try JSONDecoder().decode(FetchedMessage.self, from: Data(json.utf8))

        #expect(Conversation.deleted(raw))
    }

    @Test("a message still in the thread is not one, stamped nought or not at all")
    func keepsALiveMessage() throws {
        let stamped = """
        {"id": "1", "content": "<p>hi</p>", "properties": {"deletetime": 0}}
        """
        let bare = #"{"id": "1", "content": "<p>hi</p>"}"#

        for json in [stamped, bare] {
            let raw = try JSONDecoder().decode(FetchedMessage.self, from: Data(json.utf8))
            #expect(!Conversation.deleted(raw))
        }
    }

    @Test("an update that empties a message is a delete arriving live")
    func readsALiveDelete() {
        let post = StreamEvent.Post(
            chat: "19:room", id: "1", from: "Someone", fromMRI: "8:orgid:1",
            at: Date(timeIntervalSince1970: 1_000), text: "", html: ""
        )
        var spoken = post
        spoken.text = "still here"

        #expect(Conversation.deletes(post))
        #expect(!Conversation.deletes(spoken))
    }

    @Test("only your own message offers a delete")
    func deletesOnlyYourOwn() {
        let now = Date(timeIntervalSince1970: 1_000)
        let rows = [
            message(id: "1", text: "mine", at: now, mine: true),
            message(id: "2", text: "theirs", at: now, mine: false),
        ]

        #expect(Conversation.deletable("1", in: rows))
        #expect(!Conversation.deletable("2", in: rows))
    }

    @Test("a message already gone cannot be deleted twice")
    func deletesNothingMissing() {
        #expect(!Conversation.deletable("1", in: []))
    }

    private func message(id: String, text: String, at: Date, mine: Bool) -> Message {
        Message(
            id: id,
            author: "Someone",
            authorMRI: "8:orgid:00000000-0000-4000-8000-000000000001",
            at: at,
            blocks: HTMLText.plain(text),
            mine: mine
        )
    }
}

/// Where a message goes in the list, whichever of the four sources brought it:
/// the fetch, the push socket, the cache of a chat read earlier, or the copy
/// you typed and Teams has not confirmed.
@Suite("Message order")
struct MessageOrderTests {
    /// Teams numbers a message with the millisecond it was written.
    private static let earlierID = "1893537901424"  // 2030-01-01T22:45:01.424Z
    private static let laterID = "1893537980040"    // 2030-01-01T22:46:20.040Z

    /// The `time` on the push stream is the clock of the CLI printing the line,
    /// so a reconnect stamps yesterday's backlog with today's time. The id is
    /// the only Teams time a live message carries.
    @Test("a live message is timed by its id, not by when the CLI printed it")
    func timesALiveMessageByItsID() throws {
        let line = """
        {"event":"message","chat_id":"19:c@unq.gbl.spaces","message_id":"\(Self.laterID)",\
        "from":"Someone","from_mri":"8:orgid:1","content":"hi",\
        "time":"2030-01-02T09:30:00.123456789+00:00","source":"push"}
        """
        let event = try #require(StreamEvent.decode(line))
        guard case .message(let post) = event else {
            Issue.record("not a message")
            return
        }
        #expect(post.at == Date(timeIntervalSince1970: 1_893_537_980.040))
    }

    /// A message id that is not a timestamp leaves the line's own time standing.
    @Test("a message id that is not a timestamp falls back to the line's time")
    func keepsTheLineTimeForAnOddID() {
        #expect(Timestamp.inMessageID(Self.laterID) != nil)
        #expect(Timestamp.inMessageID("abc") == nil)
        #expect(Timestamp.inMessageID("") == nil)
        // Too small to be a millisecond count Teams would ever hand out.
        #expect(Timestamp.inMessageID("42") == nil)
    }

    /// The socket replays its backlog on a reconnect, newest first, and every
    /// line is stamped as it is printed. Arrival order is not reading order.
    @Test("a backlog replayed newest first still reads oldest first")
    func ordersAReplayedBacklog() throws {
        let replayed = Date()
        var shown: [Message] = []
        for id in [Self.laterID, Self.earlierID] {
            let post = StreamEvent.Post(
                chat: "19:c", id: id, from: "Someone", fromMRI: "8:orgid:1",
                at: Timestamp.inMessageID(id) ?? replayed, text: "x"
            )
            shown = try #require(Conversation.appended(post, to: shown, mine: false))
        }
        #expect(shown.map(\.id) == [Self.earlierID, Self.laterID])
    }

    @Test("a message already on screen is not appended twice")
    func refusesADuplicatePush() throws {
        let post = StreamEvent.Post(
            chat: "19:c", id: Self.laterID, from: "Someone", fromMRI: "8:orgid:1",
            at: Date(timeIntervalSince1970: 1_893_537_980.040), text: "x"
        )
        let once = try #require(Conversation.appended(post, to: [], mine: false))
        #expect(Conversation.appended(post, to: once, mine: false) == nil)
    }

    /// The fetch hands them back newest first, the socket in the order the
    /// backlog came out, and the cache in whatever a past session left. One
    /// order has to win, and it is the one Teams wrote them in.
    @Test("the fetch, the socket and the cache agree on one order")
    func reconcilesEverySource() {
        let fetched = Message.ordered(
            [Self.row(id: "1893537466270"), Self.row(id: Self.earlierID)].reversed()
        )
        let pushed = Self.row(id: Self.laterID)
        let cached = [Self.row(id: Self.earlierID), Self.row(id: "1893537466270")]

        // The socket got ahead of the fetch, and the cache is in the wrong order.
        let merged = Conversation.merged(fetched, with: cached + [pushed])
        #expect(merged.map(\.id) == ["1893537466270", Self.earlierID, Self.laterID])
        // And the same list whichever way round the two sides arrive.
        #expect(Conversation.merged(fetched, with: [pushed]).map(\.id) == merged.map(\.id))
        #expect(Message.ordered(cached).map(\.id) == ["1893537466270", Self.earlierID])
    }

    /// Teams stamps a message that Graph reports with no compose time nowhere
    /// else, and two written in the same millisecond tie.
    @Test("a tie breaks on the id, and a row with no time falls back to it")
    func breaksATieOnTheID() {
        let at = Date(timeIntervalSince1970: 1_893_537_980.040)
        var first = Self.row(id: "1893537980040")
        var second = Self.row(id: "1893537980041")
        first.at = at
        second.at = at
        #expect(Message.ordered([second, first]).map(\.id) == [first.id, second.id])
        // A number, not a string: 9 comes before 10.
        #expect(Message.ordered([Self.row(id: "10"), Self.row(id: "9")]).map(\.id) == ["9", "10"])

        let raw = FetchedMessage(
            id: Self.laterID, content: "<p>hi</p>", from: "8:orgid:1", imDisplayName: "Someone",
            composeTime: nil, originalArrivalTime: nil, properties: nil
        )
        #expect(Conversation.convert(raw, me: nil).at == at)
    }

    /// The copy you typed has no id yet, so it cannot be sorted with the rest.
    /// It sits under them until the real message comes back and retires it.
    @Test("the copy you typed is retired by the message Teams stored")
    func settlesTheOutboxCopy() {
        let typed = Date(timeIntervalSince1970: 1_789_166_780.000)
        let pending = Pending(chat: "19:c", text: "hi", at: typed)
        var echo = Self.row(id: Self.laterID)
        echo.mine = true
        echo.blocks = HTMLText.plain("hi")
        #expect(Conversation.settled([pending], by: [echo]) == [pending.id])
    }

    private static func row(id: String) -> Message {
        Message(
            id: id,
            author: "Someone",
            authorMRI: "8:orgid:1",
            at: Timestamp.inMessageID(id) ?? Date(timeIntervalSince1970: 0),
            blocks: HTMLText.plain("x"),
            mine: false
        )
    }
}

/// Two messages compare equal when they draw the same. The list leans on this
/// twice: a reload that found nothing new leaves the rows alone, and a row that
/// compares equal is not rebuilt.
@Suite("Message equality")
struct MessageEqualityTests {
    private func message(
        id: String = "1",
        author: String = "Someone",
        mri: String = "8:orgid:00000000-0000-4000-8000-000000000001",
        text: String = "hello",
        mine: Bool = false
    ) -> Message {
        Message(
            id: id,
            author: author,
            authorMRI: mri,
            at: Date(timeIntervalSince1970: 1_893_537_901),
            blocks: HTMLText.plain(text),
            mine: mine
        )
    }

    @Test("the same message read twice is equal")
    func equalsItself() {
        #expect(message() == message())
    }

    @Test("blocks built by separate parses compare equal")
    func comparesBlocksByWhatTheySay() {
        var one = message()
        var other = message()
        one.blocks = HTMLText.render("<p>one</p><p><b>two</b></p>")
        other.blocks = HTMLText.render("<p>one</p><p><b>two</b></p>")
        #expect(one == other)
        other.blocks = HTMLText.render("<p>one</p><p><b>three</b></p>")
        #expect(one != other)
    }

    @Test("a quote is compared right down to its nested blocks")
    func comparesQuotes() {
        let quote = "<blockquote><strong>Someone</strong><p>said this</p></blockquote>"
        #expect(HTMLText.render(quote) == HTMLText.render(quote))
        #expect(
            HTMLText.render(quote)
                != HTMLText.render("<blockquote><strong>Someone</strong><p>said that</p></blockquote>")
        )
    }

    @Test("a block is what it says, not where it sits")
    func ignoresBlockPosition() {
        let block = HTMLBlock(id: 0, kind: .paragraph([.plain("x")]))
        #expect(block == HTMLBlock(id: 7, kind: .paragraph([.plain("x")])))
    }

    @Test("the author and whose message it is are part of the comparison")
    func comparesAuthor() {
        // The row draws the avatar from the MRI, so a row that compares equal
        // must have the same one.
        #expect(message() != message(mri: "8:orgid:00000000-0000-4000-8000-000000000002"))
        #expect(message() != message(author: "Someone Else"))
        #expect(message() != message(mine: true))
    }

    @Test("a reaction landing makes the message different")
    func comparesReactions() {
        var reacted = message()
        reacted.reactions = [Reaction(key: "like", who: ["8:orgid:x"], mine: false)]
        #expect(message() != reacted)
    }
}
/// A quoted reply arriving live. The flattened text runs the quote's author
/// into the line below it, which is what the window used to draw.
@Suite("A pushed message's blocks")
struct PushedBlocksTests {
    private func post(text: String, html: String) -> StreamEvent.Post {
        StreamEvent.Post(
            chat: "19:a@thread.v2", id: "1700000000000", from: "Ada Fenwick",
            fromMRI: "8:orgid:u1", at: Date(), text: text, html: html
        )
    }

    @Test("a quoted reply keeps its quote")
    func rendersTheQuote() throws {
        // The shape Teams pushes: the quoted author and their line inside the
        // blockquote, the reply after it.
        let html = """
        <blockquote itemscope itemtype="http://schema.skype.com/Reply" itemid="1893508226988">\
        <strong itemprop="mri" itemid="8:orgid:22222222-2222-4222-8222-222222222222">\
        Cleo Wexford</strong><span itemprop="time" itemid="1893508226988"></span>\
        <p itemprop="preview">Can we switch glossary at any time?</p></blockquote>\
        <p>yes, it is independent</p>
        """

        let blocks = Conversation.blocks(of: post(text: "Cleo WexfordCan we", html: html))

        guard case .quote(let author, let quoted) = blocks.first?.kind else {
            Issue.record("first block is not a quote")
            return
        }
        #expect(author == "Cleo Wexford")
        #expect(quoted.first?.kind == .paragraph([.plain("Can we switch glossary at any time?")]))
        #expect(blocks.count == 2)
    }

    /// A CLI older than 0.6.0 sends no HTML, and the plain text is all there is.
    @Test("a message with no HTML falls back to its text")
    func fallsBackToText() {
        let blocks = Conversation.blocks(of: post(text: "hello you", html: ""))

        #expect(blocks.map(\.kind) == [.paragraph([.plain("hello you")])])
    }
}

/// Whether a message you sent has been read, which Teams shows as a small eye.
@Suite("Read receipts")
struct ReceiptTests {
    /// A message id is the compose time in milliseconds, and so is the marker.
    private static let start: Int64 = 1_893_509_360_000

    private func thread(_ count: Int, mine: Set<Int>) -> [Message] {
        (0..<count).map { n in
            Message(
                id: String(Self.start + Int64(n) * 1000),
                author: mine.contains(n) ? "You" : "Ada Fenwick",
                authorMRI: "8:orgid:11111111-1111-4111-8111-111111111111",
                at: Date(timeIntervalSince1970: TimeInterval(Self.start / 1000 + Int64(n))),
                blocks: HTMLText.plain("line \(n)"),
                mine: mine.contains(n)
            )
        }
    }

    @Test("the eye sits on the newest message of yours they have read")
    func newestRead() {
        let messages = thread(5, mine: [1, 3])
        let upTo = Self.start + 3500

        #expect(Conversation.receipted(in: messages, readUpTo: upTo) == messages[3].id)
    }

    /// Everything behind the marker has been read, but a column of eyes says no
    /// more than one does.
    @Test("only one message carries it")
    func onlyTheNewest() {
        let messages = thread(5, mine: [1, 3])
        let upTo = Self.start + 4000

        let marked = messages.filter {
            Conversation.receipted(in: messages, readUpTo: upTo) == $0.id
        }
        #expect(marked.count == 1)
        #expect(marked.first?.id == messages[3].id)
    }

    /// You sent another one after they looked. The eye stays where they got to
    /// rather than moving forward over a message they have not seen.
    @Test("a message sent after the marker takes no eye")
    func staysBehindTheMarker() {
        let messages = thread(5, mine: [1, 3])
        let upTo = Self.start + 2000

        #expect(Conversation.receipted(in: messages, readUpTo: upTo) == messages[1].id)
    }

    @Test("their own messages never take one")
    func onlyYours() {
        let messages = thread(3, mine: [])

        #expect(Conversation.receipted(in: messages, readUpTo: Self.start + 9000) == nil)
    }

    /// Nobody has read anything, or the chat is a group, or the fetch failed.
    /// All three arrive as zero and must draw nothing.
    @Test("no marker means no eye")
    func nothingWithoutAMarker() {
        let messages = thread(3, mine: [0, 1, 2])

        #expect(Conversation.receipted(in: messages, readUpTo: 0) == nil)
        #expect(Conversation.receipted(in: [], readUpTo: Self.start) == nil)
    }

    /// Teams has used other id shapes, and one that is not a number cannot be
    /// placed against the marker. Claiming it read would be a guess.
    @Test("a message id that is not a number is never claimed read")
    func unplaceableID() {
        var messages = thread(1, mine: [0])
        messages.append(
            Message(
                id: "not-a-number",
                author: "You",
                authorMRI: "8:orgid:11111111-1111-4111-8111-111111111111",
                at: Date(),
                blocks: HTMLText.plain("odd"),
                mine: true
            )
        )

        #expect(Conversation.receipted(in: messages, readUpTo: Self.start + 9000)
            == messages[0].id)
    }

    @Test("the marker is the furthest anyone but you has got")
    func furthestReader() {
        let me = "8:orgid:99999999-9999-4999-8999-999999999999"
        let rows = [
            Conversation.Receipt(mri: me, read_upto: String(Self.start + 9000)),
            Conversation.Receipt(mri: "8:orgid:1", read_upto: String(Self.start + 2000)),
            Conversation.Receipt(mri: "8:orgid:2", read_upto: String(Self.start + 5000)),
        ]

        #expect(Conversation.horizon(rows, me: me) == Self.start + 5000)
    }

    /// A chat nobody else has opened, and one where Teams sent a marker it
    /// could not parse. Both have to read as nothing.
    @Test("a chat with only your own marker reads as unread")
    func onlyYourOwn() {
        let me = "8:orgid:99999999-9999-4999-8999-999999999999"

        #expect(Conversation.horizon(
            [Conversation.Receipt(mri: me, read_upto: String(Self.start))], me: me) == 0)
        #expect(Conversation.horizon([], me: me) == 0)
        #expect(Conversation.horizon(
            [Conversation.Receipt(mri: "8:orgid:1", read_upto: "")], me: me) == 0)
    }
}

/// What the bar above the box says a message is answering.
@Suite("Reply preview")
struct ReplyPreviewTests {
    private func message(_ html: String, files: [SquadsMac.Attachment] = []) -> Message {
        Message(
            id: "1893509360719",
            author: "Ada Fenwick",
            authorMRI: "8:orgid:11111111-1111-4111-8111-111111111111",
            at: Date(),
            blocks: HTMLText.render(html),
            mine: false,
            files: files
        )
    }

    @Test("the words of a message, without its markup")
    func plainWords() {
        let preview = Conversation.preview(of: message("<p>Can we <b>ship</b> on Friday?</p>"))

        #expect(preview == "Can we ship on Friday?")
    }

    /// The bar is one line. A message that runs on has to stop somewhere, and
    /// stopping mid-word reads worse than an ellipsis.
    @Test("a long message is cut and marked")
    func cut() {
        let long = String(repeating: "widget ", count: 40)
        let preview = Conversation.preview(of: message("<p>\(long)</p>"))

        #expect(preview.count <= 91)
        #expect(preview.hasSuffix("…"))
        #expect(!preview.contains("\n"))
    }

    /// Answering a reply must show what they wrote, not what they were
    /// answering: the quote is theirs, not theirs to be quoted again.
    @Test("their own quote is left out of the preview")
    func skipsTheQuote() {
        let html = """
            <blockquote itemscope itemtype="http://schema.skype.com/Reply">\
            <p>the sizing rules are all here</p></blockquote>\
            <p>Thanks, that helps</p>
            """
        #expect(Conversation.preview(of: message(html)) == "Thanks, that helps")
    }

    /// A message can be a file and nothing else, and an empty bar would not
    /// say which message you picked.
    @Test("a message with no words falls back to its file")
    func fileOnly() {
        let file = SquadsMac.Attachment(
            id: "f1", name: "sizing.xlsx", kind: "xlsx", source: ""
        )
        #expect(Conversation.preview(of: message("", files: [file])) == "sizing.xlsx")
        #expect(Conversation.preview(of: message("")) == "Attachment")
    }
}

struct TypistTests {
    private let me = "8:orgid:00000000-0000-4000-8000-000000000001"
    private let ada = Chat.Person(id: "00000000-0000-4000-8000-00000000ada0", name: "Ada Fenwick")

    @Test("your own typing on another device is not shown")
    func leavesOutYourself() {
        let who = Conversation.typist(
            name: "", mri: me, me: me, names: [:], people: [ada], direct: true
        )
        #expect(who == nil)
    }

    @Test("a typing frame with no name is named from the chat's members")
    func namesFromMembers() {
        let who = Conversation.typist(
            name: "", mri: "8:orgid:\(ada.id)", me: me, names: [:], people: [ada], direct: false
        )
        #expect(who == "Ada Fenwick")
    }

    @Test("someone who has spoken is named from their messages first")
    func namesFromMessages() {
        let mri = "8:orgid:\(ada.id)"
        let who = Conversation.typist(
            name: "", mri: mri, me: me, names: [mri: "Ada F."], people: [ada], direct: false
        )
        #expect(who == "Ada F.")
    }

    private func pushed(_ extra: String, html: String = "") throws -> StreamEvent.Post {
        let html = html.replacingOccurrences(of: "\"", with: "\\\"")
        let line = #"{"event":"message","chat_id":"19:kettle@thread.v2","message_id":"1893537901424","#
            + #""from":"Ada Fenwick","from_mri":"8:orgid:u1","content":"","content_html":"\#(html)"\#(extra)}"#
        guard case .message(let post) = try #require(StreamEvent.decode(line)) else {
            throw CocoaError(.coderInvalidValue)
        }
        return post
    }

    private static let file = #","files":[{"id":"f1","fileName":"plan.pdf","fileType":"pdf","#
        + #""fileInfo":{"fileUrl":"https://x.test/plan.pdf"}}]"#

    @Test("a file sent with no words is on screen as soon as it is pushed")
    func showsPushedFile() throws {
        let post = try pushed(Self.file)
        #expect(!Conversation.deletes(post))
        let shown = try #require(Conversation.appended(post, to: [], mine: false))
        #expect(shown.first?.files.map(\.name) == ["plan.pdf"])
    }

    @Test("a file is fetched through its share link when it has one")
    func prefersShareLink() throws {
        func source(_ info: String) throws -> String? {
            let json = #"{"id":"f1","objectUrl":"https://x.test/object","fileInfo":\#(info)}"#
            let raw = try JSONDecoder().decode(FetchedMessage.File.self, from: Data(json.utf8))
            return Attachment(raw)?.source
        }
        let path = #""fileUrl":"https://x.test/path""#
        #expect(try source("{\(path),\"shareUrl\":\"https://x.test/share\"}") == "https://x.test/share")
        #expect(try source("{\(path),\"shareUrl\":\"\"}") == "https://x.test/path")
        #expect(try source("null") == "https://x.test/object")
    }

    @Test("a deleted message goes, whatever it still carries")
    func dropsDeleted() throws {
        #expect(Conversation.deletes(try pushed(Self.file + #","deleted":true"#)))
        #expect(Conversation.deletes(try pushed("")))
    }

    @Test("an update adds a late picture or file without calling it an edit")
    func addsLateMedia() throws {
        let before = try #require(
            Conversation.appended(try pushed("", html: "<p><img alt=\"image\"></p>"), to: [], mine: false)
        )[0]
        let src = "https://eu-api.asm.skype.com/v1/objects/0-weu-d1-abc/views/imgo"
        let after = Conversation.updated(
            before, by: try pushed(Self.file, html: "<p><img src=\"\(src)\"></p>")
        )
        #expect(HTMLBlock.pictures(in: after.blocks).count == 1)
        #expect(after.files.count == 1)
        #expect(!after.edited)
        // A reaction's update names no files, and must not take them away.
        #expect(Conversation.updated(after, by: try pushed("", html: "<p><img src=\"\(src)\"></p>")) == after)
    }
}
