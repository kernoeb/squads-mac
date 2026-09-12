import Foundation
import Testing

@testable import SquadsMac

@Suite("Avatars")
struct AvatarsTests {
    @Test("a sender's MRI becomes the ID Graph knows them by")
    func objectID() {
        #expect(Avatars.id(of: "8:orgid:1f2e3d4c-5b6a-4789-9012-3456789abcde")
            == "1f2e3d4c-5b6a-4789-9012-3456789abcde")
        #expect(Avatars.id(of: "8:lync:1f2e3d4c-5b6a-4789-9012-3456789abcde")
            == "1f2e3d4c-5b6a-4789-9012-3456789abcde")
        #expect(Avatars.id(of: "1f2e3d4c-5b6a-4789-9012-3456789abcde")
            == "1f2e3d4c-5b6a-4789-9012-3456789abcde")
    }

    /// Asking Graph about a bot always fails, so it must never cost a process.
    @Test("a bot and an unnamed sender are never asked about")
    func nothingToAsk() {
        #expect(Avatars.id(of: "28:0d8b9b4e-4e0e-4f00-8000-000000000000") == nil)
        #expect(Avatars.id(of: "") == nil)
    }

    /// Dozens of faces can appear in one scroll. This is the rule that keeps
    /// them from becoming dozens of child processes at once.
    @Test("no more faces are fetched at once than the limit allows")
    func bounded() {
        var backlog = Backlog<String>(limit: 3)
        for n in 0..<40 { backlog.add("person-\(n)") }

        var most = 0
        var done = 0
        while done < 40 {
            while let next = backlog.next() {
                #expect(next == "person-\(done)")
                most = max(most, backlog.running)
                done += 1
            }
            backlog.finished()
        }

        #expect(most == 3)
        #expect(backlog.queued == 0)
    }
}

@Suite("Chat members")
struct ChatMembersTests {
    private func decode(_ json: String) throws -> [Chat] {
        try JSONDecoder().decode([Chat].self, from: Data(json.utf8))
    }

    @Test("the members a chat lists are what the avatars are drawn from")
    func people() throws {
        let list = try decode(
            """
            [{"id": "19:abc@thread.v2", "title": "Widgets", "members": 3,
              "unread": "No", "chat_type": "chat",
              "people": [{"id": "11111111-1111-4111-8111-111111111111", "name": "Ada Fenwick"},
                         {"id": "22222222-2222-4222-8222-222222222222", "name": "Bo Ramsay"}]}]
            """
        )

        #expect(list[0].people.count == 2)
        #expect(list[0].people.first?.name == "Ada Fenwick")
    }

    /// The CLI only adds `people` when asked, and an older build never does.
    @Test("a chat list without members still reads")
    func absent() throws {
        let list = try decode(
            """
            [{"id": "19:abc@thread.v2", "title": "Widgets", "members": 3,
              "unread": "Yes", "chat_type": "chat"}]
            """
        )

        #expect(list[0].people.isEmpty)
        #expect(list[0].unread)
    }
}
