import Foundation
import Testing

@testable import SquadsMac

@Suite("Chat list")
struct ChatsTests {
    private func chat(_ id: String, unread: Bool) -> Chat {
        Chat(id: id, title: id, members: 2, kind: "chat", unread: unread)
    }

    @Test("the chat on screen does not come back unread from a refresh")
    func openStaysRead() {
        // What the service still says, because the receipt has not landed yet.
        let fetched = [chat("a", unread: true), chat("b", unread: false)]
        let shown = [chat("a", unread: false), chat("b", unread: false)]

        let list = Chats.reconciled(fetched, with: shown, open: "a", unreceipted: false)

        #expect(list.first { $0.id == "a" }?.unread == false)
    }

    @Test("a chat nobody opened keeps the unread the service reports")
    func othersKeepTheirBadge() {
        let fetched = [chat("a", unread: false), chat("b", unread: true)]
        let shown = [chat("a", unread: false), chat("b", unread: false)]

        let list = Chats.reconciled(fetched, with: shown, open: "a", unreceipted: false)

        #expect(list.first { $0.id == "b" }?.unread == true)
    }

    @Test("a receipt that failed lets the badge come back")
    func failedReceiptShows() {
        let fetched = [chat("a", unread: true)]
        let shown = [chat("a", unread: false)]

        let list = Chats.reconciled(fetched, with: shown, open: "a", unreceipted: true)

        #expect(list.first { $0.id == "a" }?.unread == true)
    }

    @Test("a failed receipt still shows read once the service agrees")
    func failedReceiptFollowsTheService() {
        // Telling Teams failed, but something else marked it read since.
        let fetched = [chat("a", unread: false)]
        let shown = [chat("a", unread: false)]

        let list = Chats.reconciled(fetched, with: shown, open: "a", unreceipted: true)

        #expect(list.first { $0.id == "a" }?.unread == false)
    }

    @Test("unread marked here since the fetch is not lost")
    func localUnreadSurvives() {
        // A message arrived while the list was in flight, so it is not in what
        // came back.
        let fetched = [chat("a", unread: false), chat("b", unread: false)]
        let shown = [chat("a", unread: false), chat("b", unread: true)]

        let list = Chats.reconciled(fetched, with: shown, open: "a", unreceipted: false)

        #expect(list.first { $0.id == "b" }?.unread == true)
    }

    @Test("with nothing open the service is taken at its word")
    func nothingOpen() {
        let fetched = [chat("a", unread: true), chat("b", unread: false)]
        let shown = [chat("a", unread: false), chat("b", unread: false)]

        let list = Chats.reconciled(fetched, with: shown, open: nil, unreceipted: false)

        #expect(list.map(\.unread) == [true, false])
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
        let shown = Chats.restored([chat("a", unread: true), chat("b", unread: true)]
            .map(ChatsCache.Row.init))
        let fetched = [chat("a", unread: false), chat("b", unread: true)]

        let list = Chats.reconciled(fetched, with: shown, open: nil, unreceipted: false)

        #expect(list.map(\.unread) == [false, true])
    }

    /// The other half of it: what the window learnt itself between the paint
    /// and the fetch is not a snapshot, and must survive.
    @Test("a message arriving on a restored row still holds its badge")
    func liveUnreadSurvivesTheFetch() {
        var shown = Chats.restored([chat("a", unread: false)].map(ChatsCache.Row.init))
        // What `apply` does when the push stream delivers one.
        shown[0].unread = true
        // The fetch was already in flight, so it knows nothing about it.
        let fetched = [chat("a", unread: false)]

        let list = Chats.reconciled(fetched, with: shown, open: nil, unreceipted: false)

        #expect(list.first?.unread == true)
    }

    /// Opening a restored row sends the receipt before the first fetch lands.
    /// The service still says unread when it does, and must not be believed.
    @Test("a restored chat opened before the fetch does not come back unread")
    func openedFromCache() {
        let shown = Chats.restored([chat("a", unread: false)].map(ChatsCache.Row.init))
        let fetched = [chat("a", unread: true)]

        let list = Chats.reconciled(fetched, with: shown, open: "a", unreceipted: false)

        #expect(list.first?.unread == false)
    }
}
