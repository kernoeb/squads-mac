import Foundation
import Testing
@testable import SquadsMac

/// `squads-cli` writes tracing warnings above the JSON on stdout, so the
/// fixture is a whole made-up stdout, not a tidy JSON file.
@Suite("CLI output")
struct CLIOutputTests {
    private let stdout = Fixtures.text("chats-list.stdout")

    @Test("the chat list is found below the tracing warnings")
    func findsJSONBody() throws {
        let body = try CLI.jsonBody(of: stdout)
        #expect(body.hasPrefix("["))
        let chats = try JSONDecoder().decode([Chat].self, from: Data(body.utf8))
        #expect(chats.count == 4)
        #expect(chats.allSatisfy { $0.id.hasPrefix("19:") })
        #expect(chats.contains { $0.isMeeting })
    }

    @Test("stdout with no JSON at all is an error, not an empty list")
    func refusesOutputWithoutJSON() {
        #expect(throws: CLI.Failure.self) { try CLI.jsonBody(of: "WARN nothing to say\n") }
    }

    /// The CLI prints "Yes" or "No", never a boolean.
    @Test("unread decodes from the word the CLI prints")
    func decodesUnread() throws {
        let json = """
        [{"id":"19:a@thread.v2","title":"a","members":2,"unread":"Yes","chat_type":"chat"},
         {"id":"19:b@thread.v2","title":"b","members":3,"unread":"No","chat_type":"chat"}]
        """
        let chats = try JSONDecoder().decode([Chat].self, from: Data(json.utf8))
        #expect(chats.map(\.unread) == [true, false])
    }

    @Test("colour codes are stripped from a complaint")
    func stripsANSI() {
        #expect(CLI.stripANSI("\u{1B}[33m⚡ Update available\u{1B}[0m") == "⚡ Update available")
    }

    @Test("both timestamp shapes parse")
    func parsesTimestamps() throws {
        // What a fetched message carries: seven fractional digits.
        let fetched = try #require(Timestamp.parse("2030-01-01T08:55:26.7090000Z"))
        // What the event stream carries: six, with an offset.
        let streamed = try #require(Timestamp.parse("2030-01-01T15:06:38.231903+00:00"))
        #expect(fetched < streamed)
        #expect(Timestamp.parse("2030-01-01T08:55:26Z") != nil)
        #expect(Timestamp.parse("never") == nil)
    }

    /// Dropping the `auth status` call is only safe if a failed command still
    /// says what is wrong.
    @Test("a failed command says whether the account is signed out")
    func readsSignOutFromAnyFailure() {
        #expect(CLI.saysSignedOut("Not authenticated. Run 'squads-cli auth login' first."))
        #expect(!CLI.saysSignedOut("Failed to send message: 404 Not Found"))
    }

    /// The refresh token dying reads as a 400 from Microsoft, not as the CLI's
    /// own wording. Missing it left the window painting the raw body.
    @Test("an expired refresh token counts as signed out")
    func readsSignOutFromADeadToken() {
        let complaint = #"Failed to renew refresh token: 400 Bad Request - {"error":"invalid_grant","error_description":"AADSTS70043: The refresh token has expired"}"#
        #expect(CLI.saysSignedOut(complaint))
        #expect(!CLI.saysSignedOut("Failed to renew presence: 503 Service Unavailable"))
    }

    @Test("a Teams token refused with a 401 counts as signed out")
    func readsSignOutFromA401() {
        let complaint = #"Failed to get conversations: 401 Unauthorized - {"errorCode":911,"message":"Authentication failed."}"#
        #expect(CLI.saysSignedOut(complaint))
        #expect(CLI.saysSignedOut("Failed to get user details: 401 Unauthorized - "))
        #expect(!CLI.saysSignedOut("Failed to get conversations: 403 Forbidden"))
    }
}
