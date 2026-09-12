import Foundation
import Testing

@testable import SquadsMac

/// What a reaction is, and the one thing that separates a tenant's own emote
/// from a built-in emoji.
@Suite("Reactions")
struct ReactionsTests {
    private var fetched: [FetchedMessage] {
        let data = Data(Fixtures.text("chat-messages.json").utf8)
        return (try? JSONDecoder().decode([FetchedMessage].self, from: data)) ?? []
    }

    private var rows: [ReactionRow] {
        let data = Data(Fixtures.text("chat-reactions.json").utf8)
        return (try? JSONDecoder().decode([ReactionRow].self, from: data)) ?? []
    }

    @Test("a fetched message carries who reacted and with what")
    func readsEmotions() throws {
        let raw = try #require(fetched.first { $0.id == "1893509360719" })
        let message = Conversation.convert(raw, me: nil)
        #expect(message.reactions.count == 1)
        #expect(message.reactions[0].key == "like")
        #expect(message.reactions[0].count == 2)
        #expect(message.reactions[0].emote == nil)
        #expect(!message.reactions[0].mine)
    }

    @Test("your own reaction is the one a click takes back")
    func knowsYourOwn() throws {
        let mine = "8:orgid:11111111-1111-4111-8111-111111111111"
        let raw = try #require(fetched.first { $0.id == "1893509360719" })
        #expect(Conversation.convert(raw, me: mine).reactions[0].mine)
        #expect(!Conversation.convert(raw, me: "8:orgid:nobody").reactions[0].mine)
    }

    /// The semicolon is the whole difference. Nothing about the name says
    /// which it is, and a tenant is free to call its own emote `heart`.
    @Test("a semicolon is what makes a reaction key a custom emote")
    func separatesCustomFromBuiltIn() {
        let key = "hurray-acme;0-weu-d7-cccccccccccccccccccccccccccccc01"
        #expect(Emote.objectID(of: key) == "0-weu-d7-cccccccccccccccccccccccccccccc01")
        #expect(Emote.name(of: key) == "hurray-acme")
        #expect(Emote.objectID(of: "like") == nil)
        #expect(Emote.name(of: "like") == nil)
        // A tenant emote named after a built-in is still a tenant emote.
        #expect(Emote.objectID(of: "heart;0-weu-d7-cccccccccccccccccccccccccccccc01") != nil)
        // Half a key names nothing.
        #expect(Emote.objectID(of: ";0-weu-d7-abc") == nil)
        #expect(Emote.objectID(of: "heart;") == nil)
        #expect(Emote.name(of: "heart;") == nil)
    }

    @Test("a custom emote on a message keeps its object id")
    func readsCustomEmote() throws {
        let raw = try #require(fetched.first { $0.id == "1893508431532" })
        let message = Conversation.convert(raw, me: nil)
        #expect(message.reactions.count == 2)
        #expect(message.reactions[0].emote == "0-weu-d7-cccccccccccccccccccccccccccccc01")
        #expect(message.reactions[0].count == 2)
        // A skin tone is a built-in emoji, not an emote, whatever it looks like.
        #expect(message.reactions[1].key == "yes-tone3")
        #expect(message.reactions[1].emote == nil)
    }

    /// `chats reactions` prints one row per person. The chips are per key, so
    /// the rows have to come back together in the order they first appeared.
    @Test("the rows read back after an update group onto their key")
    func groupsRows() {
        let mine = "8:orgid:77777777-7777-4777-8777-777777777777"
        let reactions = Reaction.from(rows, me: mine)
        #expect(reactions.map(\.key) == [
            "hurray-acme;0-weu-d7-cccccccccccccccccccccccccccccc01", "like",
        ])
        #expect(reactions.map(\.count) == [2, 1])
        #expect(reactions.map(\.mine) == [false, true])
    }

    /// Taking a reaction back does not remove the key: Teams leaves it behind
    /// with nobody on it. Drawn as written, every message ever reacted to would
    /// keep an empty chip forever.
    @Test("a reaction nobody is left on is no reaction at all")
    func readsNone() throws {
        let withdrawn = try #require(fetched.first { $0.id == "1893484079193" })
        #expect(withdrawn.properties?.emotions?.count == 1)
        #expect(Conversation.convert(withdrawn, me: nil).reactions.isEmpty)
        #expect(Reaction.from([ReactionRow](), me: nil).isEmpty)
    }

    /// The chip moves on the click, before Teams has been told. These are the
    /// four things that click can mean.
    @Test("a click adds your reaction, or takes it back")
    func togglesOptimistically() {
        let me = "8:orgid:11111111-1111-4111-8111-111111111111"
        let other = "8:orgid:22222222-2222-4222-8222-222222222222"

        // Nobody has used it yet.
        let added = Conversation.toggled([], key: "like", me: me, remove: false)
        #expect(added.map(\.key) == ["like"])
        #expect(added[0].mine && added[0].who == [me])

        // Someone else has. You join them.
        let shared = [Reaction(key: "like", who: [other], mine: false)]
        let joined = Conversation.toggled(shared, key: "like", me: me, remove: false)
        #expect(joined[0].count == 2 && joined[0].mine)

        // Taking yours back leaves theirs.
        let both = [Reaction(key: "like", who: [other, me], mine: true)]
        let left = Conversation.toggled(both, key: "like", me: me, remove: true)
        #expect(left[0].who == [other] && !left[0].mine)

        // Taking back the only one leaves no chip at all.
        let alone = [Reaction(key: "like", who: [me], mine: true)]
        #expect(Conversation.toggled(alone, key: "like", me: me, remove: true).isEmpty)
    }

    /// Teams sends a toned reaction as `<key>-tone1` and lists only the untoned
    /// emoji, so without this a real reaction draws as the word "yes-tone3".
    @Test("a skin tone suffix draws the toned character")
    func drawsSkinTones() {
        let known = ["yes": "👍", "heart": "❤️"]
        let drawn = { Emoji.character(of: $0, in: known) }
        #expect(drawn("yes") == "👍")
        #expect(drawn("yes-tone3") == "👍\u{1F3FD}")
        #expect(drawn("yes-tone1") == "👍\u{1F3FB}")
        #expect(drawn("yes-tone5") == "👍\u{1F3FF}")
        // Out of range, an unknown base, and a key nothing knows.
        #expect(drawn("yes-tone9") == nil)
        #expect(drawn("nosuch-tone1") == nil)
        #expect(drawn("acks") == nil)
    }

    /// Teams serves no list of a tenant's emotes, so the picker offers the ones
    /// that have turned up on messages. Built-ins are not emotes and never join.
    @Test("only custom emotes are remembered for the picker")
    func remembersEmotesOnly() {
        let first = Emotes.remembered([], seeing: ["like", "a;0-weu-d7-1", "b;0-weu-d7-2"], keep: 3)
        #expect(first == ["a;0-weu-d7-1", "b;0-weu-d7-2"])
        // Seeing one again does not list it twice, and the newest comes first.
        let again = Emotes.remembered(first, seeing: ["a;0-weu-d7-1", "c;0-weu-d7-3"], keep: 3)
        #expect(again == ["c;0-weu-d7-3", "a;0-weu-d7-1", "b;0-weu-d7-2"])
        // Nothing new leaves the list exactly as it was.
        #expect(Emotes.remembered(again, seeing: ["like"], keep: 3) == again)
        // The oldest falls off the end rather than the picker growing forever.
        #expect(Emotes.remembered(again, seeing: ["d;0-weu-d7-4"], keep: 3).count == 3)
    }

    /// A reaction arrives as a `message_update` carrying the message's own
    /// text. Taken as an edit, every reaction would stamp "edited" on a message
    /// nobody touched.
    @Test("a reaction coming back as an update is not an edit")
    func tellsAReactionFromAnEdit() {
        let message = Message(
            id: "1", author: "Bo Ramsay", authorMRI: "8:orgid:a", at: Date(),
            blocks: HTMLText.plain("hello there"), mine: false
        )
        #expect(!Conversation.rewrites("hello there", of: message))
        // Whitespace alone is not a rewrite: the stream flattens the HTML.
        #expect(!Conversation.rewrites("  hello there\n", of: message))
        #expect(!Conversation.rewrites("", of: message))
        #expect(Conversation.rewrites("hello there, actually no", of: message))
    }

    /// Reactions wrap onto the next line. A popular message collects a dozen,
    /// and a message column is not wide enough for a dozen in a row.
    @Test("chips wrap onto the next line rather than off the edge")
    func wrapsChips() {
        let chip = CGSize(width: 40, height: 20)
        let one = FlowRow.rows(Array(repeating: chip, count: 3), within: 200, spacing: 4)
        #expect(one.count == 1)
        let two = FlowRow.rows(Array(repeating: chip, count: 6), within: 140, spacing: 4)
        #expect(two.map(\.items.count) == [3, 3])
        // One chip wider than the whole row still gets a line to itself.
        let wide = FlowRow.rows([CGSize(width: 400, height: 20), chip], within: 100, spacing: 4)
        #expect(wide.map(\.items.count) == [1, 1])
        #expect(FlowRow.rows([], within: 100, spacing: 4).isEmpty)
    }
}
