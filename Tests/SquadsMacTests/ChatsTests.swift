import Foundation
import Testing

@testable import SquadsMac

@Suite("Chat list")
struct ChatsTests {
    private func chat(_ id: String, unread: Bool) -> Chat {
        Chat(id: id, title: id, members: 2, kind: "chat", unread: unread)
    }

    @Test("Notes is at the top of the list, though no fetch ever returns it")
    func putsNotesFirst() {
        let list = Chats.withNotes([chat("a", unread: false)])

        #expect(list.first?.id == "48:notes")
        #expect(list.first?.isNotes == true)
        #expect(list.map(\.id) == ["48:notes", "a"])
    }

    /// The row is written to the cache with the rest and comes back from it, so
    /// adding it again must not leave two.
    @Test("adding Notes to a list that already has it changes nothing")
    func addsNotesOnce() {
        let once = Chats.withNotes([chat("a", unread: false)])

        #expect(Chats.withNotes(once).map(\.id) == once.map(\.id))
    }

    @Test("an ordinary chat is not Notes")
    func tellsNotesApart() {
        #expect(chat("a", unread: false).isNotes == false)
    }

    @Test("the chat on screen does not come back unread from a refresh")
    func openStaysRead() {
        // What the service still says, because the receipt has not landed yet.
        let fetched = [chat("a", unread: true), chat("b", unread: false)]

        let list = Chats.reconciled(fetched, keeping: [], open: "a", unreceipted: false)

        #expect(list.first { $0.id == "a" }?.unread == false)
    }

    @Test("a chat nobody opened keeps the unread the service reports")
    func othersKeepTheirBadge() {
        let fetched = [chat("a", unread: false), chat("b", unread: true)]

        let list = Chats.reconciled(fetched, keeping: [], open: "a", unreceipted: false)

        #expect(list.first { $0.id == "b" }?.unread == true)
    }

    @Test("a receipt that failed lets the badge come back")
    func failedReceiptShows() {
        let fetched = [chat("a", unread: true)]

        let list = Chats.reconciled(fetched, keeping: [], open: "a", unreceipted: true)

        #expect(list.first { $0.id == "a" }?.unread == true)
    }

    @Test("a failed receipt still shows read once the service agrees")
    func failedReceiptFollowsTheService() {
        // Telling Teams failed, but something else marked it read since.
        let fetched = [chat("a", unread: false)]

        let list = Chats.reconciled(fetched, keeping: [], open: "a", unreceipted: true)

        #expect(list.first { $0.id == "a" }?.unread == false)
    }

    @Test("unread marked here since the fetch is not lost")
    func localUnreadSurvives() {
        // A message arrived while the list was in flight, so it is not in what
        // came back.
        let fetched = [chat("a", unread: false), chat("b", unread: false)]

        let list = Chats.reconciled(fetched, keeping: ["b"], open: "a", unreceipted: false)

        #expect(list.first { $0.id == "b" }?.unread == true)
    }

    @Test("with nothing open the service is taken at its word")
    func nothingOpen() {
        let fetched = [chat("a", unread: true), chat("b", unread: false)]

        let list = Chats.reconciled(fetched, keeping: [], open: nil, unreceipted: false)

        #expect(list.map(\.unread) == [true, false])
    }

    /// The badge used to be kept for as long as the window was open, so a chat
    /// read on a phone stayed unread here until the app was relaunched.
    @Test("a chat read on another device loses its badge on the next fetch")
    func readElsewhereClears() {
        // Marked unread here by a push message, then read on the phone.
        let fetched = [chat("a", unread: false)]

        let list = Chats.reconciled(fetched, keeping: [], open: nil, unreceipted: false)

        #expect(list.first { $0.id == "a" }?.unread == false)
    }
}

@Suite("Moving a chat up")
@MainActor
struct ChatsLiftTests {
    private func row(_ id: String) -> Chat {
        Chat(id: id, title: id, members: 2, kind: "chat", unread: false, people: [])
    }

    @Test("sending a message puts its chat at the top without waiting for the echo")
    func sendLifts() {
        let chats = Chats(showing: [row("a"), row("b"), row("c")])
        chats.lift("c")
        #expect(chats.all.map(\.id) == ["c", "a", "b"])
    }

    @Test("a chat that is not in the list changes nothing")
    func unknownStays() {
        let chats = Chats(showing: [row("a"), row("b")])
        chats.lift("z")
        #expect(chats.all.map(\.id) == ["a", "b"])
    }
}

/// The push stream's side of unread: what your own read marker moving does.
@Suite("Unread from the push stream")
@MainActor
struct ChatsApplyTests {
    private let me = "8:orgid:11111111-1111-4111-8111-111111111111"
    private let them = "8:orgid:22222222-2222-4222-8222-222222222222"

    private func list(unread: Bool) -> Chats {
        let chats = Chats(showing: [
            Chat(id: "a", title: "a", members: 2, kind: "chat", unread: unread, people: []),
        ])
        chats.me = me
        return chats
    }

    /// The bug this fixes: the badge stayed until the app was relaunched.
    @Test("reading the chat on another device clears the badge")
    func ownReadClears() {
        let chats = list(unread: true)

        chats.apply(.unread(chat: "a", unread: false))

        #expect(chats.all.first?.unread == false)
    }

    @Test("a message you have not read raises the badge")
    func unreadRaises() {
        let chats = list(unread: false)

        chats.apply(.unread(chat: "a", unread: true))

        #expect(chats.all.first?.unread == true)
    }

    /// You are looking at it, and the receipt for it may still be in flight.
    @Test("the chat on screen never takes a badge")
    func openStaysClear() {
        let chats = list(unread: false)
        chats.open = "a"

        chats.apply(.unread(chat: "a", unread: true))

        #expect(chats.all.first?.unread == false)
    }

    /// The bug this fixes: a group quiet since July never came up when someone
    /// wrote in it, because the fetch only returns the 50 most recent chats.
    @Test("a message in a chat the list does not hold fetches the list once")
    func unknownChatFetches() async {
        let chats = list(unread: false)
        var fetches = 0
        chats.refetch = {
            fetches += 1
            await Task.yield()
        }
        let post = StreamEvent.Post(
            chat: "z", id: "1893509360719", from: "Them", fromMRI: them,
            at: Date(timeIntervalSince1970: 1_893_509_360), text: "hi", html: ""
        )

        chats.apply(.message(post))
        chats.apply(.message(post))
        for _ in 0..<5 { await Task.yield() }

        #expect(fetches == 1)
        #expect(chats.all.map(\.id) == ["a"])
    }

    /// A group chat would lose its badge the moment anyone else looked at it.
    @Test("a colleague moving their own marker leaves the badge alone")
    func theirReadKeepsIt() {
        let chats = list(unread: true)

        chats.apply(.read(chat: "a", by: them, upTo: 1_893_509_360_719))

        #expect(chats.all.first?.unread == true)
    }
}

@Suite("Chat list cache")
struct ChatsCacheTests {
    private func chat(_ id: String, unread: Bool, title: String = "") -> Chat {
        Chat(
            id: id, title: title.isEmpty ? id : title, members: 2, kind: "chat", unread: unread,
            people: [Chat.Person(id: "person-\(id)", name: "Person \(id)")]
        )
    }

    private func file() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "squads-mac-cache-test-\(UUID().uuidString).json")
    }

    @Test("what is written comes back")
    func roundTrip() {
        let path = file()
        defer { try? FileManager.default.removeItem(at: path) }
        let rows = [chat("a", unread: false), chat("b", unread: true)].map(ChatsCache.Row.init)

        ChatsCache.write(rows, to: path)

        #expect(ChatsCache.read(from: path) == rows)
    }

    /// The one field a snapshot must not carry. There is no place to put it, so
    /// this pins that the shape stays that way.
    @Test("a cached row has nowhere to record unread")
    func noUnreadField() throws {
        let path = file()
        defer { try? FileManager.default.removeItem(at: path) }

        ChatsCache.write([chat("a", unread: true)].map(ChatsCache.Row.init), to: path)

        let text = try String(contentsOf: path, encoding: .utf8)
        #expect(!text.contains("unread"))
    }

    @Test("a snapshot older than the window is not painted")
    func stale() {
        let path = file()
        defer { try? FileManager.default.removeItem(at: path) }
        let rows = [chat("a", unread: false)].map(ChatsCache.Row.init)
        let old = Date().addingTimeInterval(-ChatsCache.keepFor - 60)

        ChatsCache.write(rows, to: path, at: old)

        #expect(ChatsCache.read(from: path) == nil)
        #expect(ChatsCache.read(from: path, now: old.addingTimeInterval(60)) == rows)
    }

    @Test("a file from another build, or none at all, is ignored")
    func unusable() throws {
        let path = file()
        defer { try? FileManager.default.removeItem(at: path) }

        #expect(ChatsCache.read(from: path) == nil)

        try Data("not json".utf8).write(to: path)
        #expect(ChatsCache.read(from: path) == nil)

        try Data(#"{"version": 99, "written": 0, "chats": [{"id": "a"}]}"#.utf8).write(to: path)
        #expect(ChatsCache.read(from: path) == nil)
    }

    @Test("an empty snapshot leaves the skeleton alone")
    func empty() {
        let path = file()
        defer { try? FileManager.default.removeItem(at: path) }

        ChatsCache.write([], to: path)

        #expect(ChatsCache.read(from: path) == nil)
    }

    @Test("a restored list keeps its titles and members, and claims nothing unread")
    func restoredIsRead() {
        let rows = [
            chat("a", unread: true, title: "Widgets"),
            chat("b", unread: true, title: "Sprockets"),
        ].map(ChatsCache.Row.init)

        let list = Chats.restored(rows)

        #expect(list.map(\.title) == ["Widgets", "Sprockets"])
        #expect(list.first?.people.first?.name == "Person a")
        #expect(list.allSatisfy { !$0.unread })
    }

    /// The hazard the cache adds: a badge the last run saw coming back as if it
    /// were news. The fetch is the only thing that may light one up.
    @Test("a fetch over a restored list is taken at its word")
    func restoredDefersToTheFetch() {
        // Restored rows carry no unread, so nothing here is fresh.
        let fetched = [chat("a", unread: false), chat("b", unread: true)]

        let list = Chats.reconciled(fetched, keeping: [], open: nil, unreceipted: false)

        #expect(list.map(\.unread) == [false, true])
    }

    /// The other half of it: what the window learnt itself between the paint
    /// and the fetch is not a snapshot, and must survive.
    @Test("a message arriving on a restored row still holds its badge")
    func liveUnreadSurvivesTheFetch() {
        // The fetch was already in flight when `apply` marked it, so it knows
        // nothing about the message.
        let fetched = [chat("a", unread: false)]

        let list = Chats.reconciled(fetched, keeping: ["a"], open: nil, unreceipted: false)

        #expect(list.first?.unread == true)
    }

    /// Opening a restored row sends the receipt before the first fetch lands.
    /// The service still says unread when it does, and must not be believed.
    @Test("a restored chat opened before the fetch does not come back unread")
    func openedFromCache() {
        let fetched = [chat("a", unread: true)]

        let list = Chats.reconciled(fetched, keeping: [], open: "a", unreceipted: false)

        #expect(list.first?.unread == false)
    }
}
