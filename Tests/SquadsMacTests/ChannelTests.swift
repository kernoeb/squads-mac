import Foundation
import Testing
@testable import SquadsMac

/// What `teams channels --format json` gives, and how a channel's posts and
/// replies are put in order.
@Suite("Channels")
struct ChannelTests {
    private var channels: [Channel] {
        let data = Data(Fixtures.text("teams-channels.json").utf8)
        return (try? JSONDecoder().decode([Channel].self, from: data)) ?? []
    }

    private var messages: [Message] {
        let data = Data(Fixtures.text("channel-messages.json").utf8)
        let rows = (try? JSONDecoder().decode([FetchedMessage].self, from: data)) ?? []
        return rows.map { Conversation.convert($0, me: nil) }
    }

    @Test("a channel row keeps its team, its unread flag and its last activity")
    func decodes() throws {
        let general = try #require(channels.first)
        #expect(general.team == "Widget Team")
        #expect(general.teamID == "19:00000000000000000000000000000t01@thread.tacv2")
        #expect(!general.unread)
        #expect(general.favorite)
        #expect(general.lastActivity != nil)
        #expect(channels[1].unread)
        #expect(channels[1].lastActivity == nil)
    }

    @Test("channels are grouped under their team, in the order Teams lists them")
    func groups() {
        let teams = Channels.grouped(channels)
        #expect(teams.map(\.team) == ["Widget Team", "Example Org"])
        #expect(teams[0].channels.map(\.name) == ["General", "gadgets"])
    }

    @Test("only a channel id has the channel shape")
    func tellsChannelsFromChats() {
        #expect(Channel.isChannel("19:00000000000000000000000000000c01@thread.tacv2"))
        #expect(!Channel.isChannel("19:00000000000000000000000000000a01@thread.v2"))
        #expect(!Channel.isChannel("19:a_b@unq.gbl.spaces"))
    }

    @Test("a reply names its post, and a post names itself")
    func readsThreads() throws {
        let reply = try #require(messages.first { $0.id == "1795167000000" })
        #expect(reply.thread == "1795165200000")
        #expect(reply.isReply)
        let post = try #require(messages.first { $0.id == "1795165200000" })
        #expect(post.thread == post.id)
        #expect(!post.isReply)
    }

    @Test("a chat message belongs to no thread")
    func chatsAreFlat() throws {
        let data = Data(Fixtures.text("chat-messages.json").utf8)
        let rows = try JSONDecoder().decode([FetchedMessage].self, from: data)
        #expect(rows.allSatisfy { Conversation.convert($0, me: nil).thread == nil })
    }

    @Test("each post is followed by its replies, the latest active thread last")
    func threads() {
        let order = Message.threaded(messages).map(\.id)
        #expect(order == [
            // The post this reply answers was not fetched: a thread of its own.
            "1795262400000",
            "1795341600000",
            // Replied to last, so it ends the list although it was posted first.
            "1795165200000", "1795167000000", "1795420800000",
        ])
    }

    @Test("a reply is set in under its post, but not when the post is missing")
    func indents() {
        let lines = Message.lines(Message.threaded(messages))
        let indented = lines.filter(\.indents).map(\.id)
        #expect(indented == ["1795167000000", "1795420800000"])
    }

    @Test("a new post shows its author even after a reply by the same person")
    func postsHead() {
        let lines = Message.lines(Message.threaded(messages))
        let post = lines.first { $0.id == "1795165200000" }
        #expect(post?.heads == true)
    }

    @Test("each thread becomes one card, with its replies in it")
    func cards() {
        let cards = Message.threads(Message.lines(Message.threaded(messages)))
        #expect(cards.map { $0.map(\.id) } == [
            ["1795262400000"],
            ["1795341600000"],
            ["1795165200000", "1795167000000", "1795420800000"],
        ])
    }

    @Test("a folded team lists its favourites and the channel on screen")
    func folds() {
        let team = Channels.grouped(channels)[0].channels
        #expect(Channels.shown(team, all: false, open: nil).map(\.name) == ["General"])
        #expect(Channels.shown(team, all: false, open: team[1].id).map(\.name) == ["General", "gadgets"])
        #expect(Channels.shown(team, all: true, open: nil).count == 2)
    }

    @Test("the disk copy keeps the list but not unread, and expires")
    func caches() throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "channels-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = channels.map {
            ChannelsCache.Row(id: $0.id, name: $0.name, teamID: $0.teamID, team: $0.team, favorite: $0.favorite)
        }
        let written = Date(timeIntervalSince1970: 1_795_000_000)
        ChannelsCache.write(rows, to: file, at: written)

        let back = try #require(ChannelsCache.read(from: file, now: written))
        #expect(back == rows)
        #expect(back.map(\.channel).allSatisfy { !$0.unread })
        #expect(ChannelsCache.read(from: file, now: written.addingTimeInterval(8 * 24 * 3600)) == nil)
    }
}
