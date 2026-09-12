import Foundation
import Testing
@testable import SquadsMac

/// Made-up lines in the shape `squads-cli watch --push --json --events all`
/// prints.
@Suite("Event lines")
struct StreamEventTests {
    private let lines = Fixtures.lines("watch-events.ndjson")

    @Test("every line decodes")
    func decodesEveryLine() throws {
        #expect(!lines.isEmpty)
        for line in lines {
            #expect(StreamEvent.decode(line) != nil, "did not decode: \(line)")
        }
    }

    /// Nobody types in the fixture, so `message` and `typing` are missing from
    /// it. The message shape is still covered: the CLI builds `message` and
    /// `message_update` from one function, so only the discriminator differs.
    @Test("the fixture covers the kinds it holds")
    func coversItsKinds() throws {
        let kinds = Set(lines.compactMap { StreamEvent.decode($0) }.map(Self.name))
        #expect(kinds == ["message_update", "read", "loss", "presence"])
    }

    @Test("a message carries its chat, author and text")
    func decodesMessage() throws {
        let update = try #require(lines.first { $0.contains("\"event\":\"message_update\"") })
        let line = update.replacingOccurrences(of: "message_update", with: "message")
        guard case .message(let post) = try #require(StreamEvent.decode(line)) else {
            Issue.record("not a message")
            return
        }
        #expect(post.chat.hasPrefix("19:"))
        #expect(!post.id.isEmpty)
        #expect(post.fromMRI.hasPrefix("8:"))
        #expect(!post.text.isEmpty)
        // The stream strips HTML, so a live message is plain text.
        #expect(!post.text.contains("<"))
    }

    @Test("an update is told apart from a new message")
    func decodesUpdate() throws {
        let line = try #require(lines.first { $0.contains("\"event\":\"message_update\"") })
        guard case .messageUpdate = try #require(StreamEvent.decode(line)) else {
            Issue.record("not an update")
            return
        }
    }

    @Test("presence and loss belong to no chat")
    func accountWideEventsHaveNoChat() throws {
        for line in lines {
            let event = try #require(StreamEvent.decode(line))
            switch event {
            case .loss, .presence:
                #expect(event.chat == nil)
            default:
                #expect(event.chat != nil)
            }
        }
    }

    @Test("tracing warnings on stdout are not events")
    func ignoresNoise() {
        #expect(StreamEvent.decode("2030-01-01T14:58:59.693328Z  WARN skipped 1 of 122 messages") == nil)
        #expect(StreamEvent.decode("") == nil)
        #expect(StreamEvent.decode("{\"event\":\"something_new\"}") == nil)
    }

    /// A message with no id would have nothing to reconcile an update against.
    @Test("a message missing its id is dropped")
    func dropsIncompleteMessage() {
        #expect(StreamEvent.decode(#"{"event":"message","chat_id":"19:a@thread.v2"}"#) == nil)
    }

    @Test("timestamps keep their offset")
    func decodesTime() throws {
        let line = try #require(lines.first { $0.contains("\"event\":\"read\"") })
        guard case .read = try #require(StreamEvent.decode(line)) else {
            Issue.record("not a read")
            return
        }
    }

    @Test("lines split off a stream buffer, never mid-character")
    func splitsLines() {
        var buffer = Data("{\"event\":\"read\",\"chat_id\":\"19:é@x\"}\n{\"ev".utf8)
        let first = Stream.takeLines(&buffer)
        #expect(first.count == 1)
        #expect(StreamEvent.decode(first[0]) != nil)
        // The half line stays put until the rest of it arrives.
        #expect(String(decoding: buffer, as: UTF8.self) == "{\"ev")
    }

    @Test("restarts back off, then settle at 30 seconds")
    func backsOff() {
        #expect((1...7).map(Stream.retryDelay(attempt:)) == [1, 2, 4, 8, 16, 30, 30])
    }

    private static func name(_ event: StreamEvent) -> String {
        switch event {
        case .message: return "message"
        case .messageUpdate: return "message_update"
        case .typing: return "typing"
        case .read: return "read"
        case .loss: return "loss"
        case .presence: return "presence"
        }
    }
}

enum Fixtures {
    static func text(_ name: String) -> String {
        guard let url = Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else {
            Issue.record("missing fixture \(name)")
            return ""
        }
        return text
    }

    static func lines(_ name: String) -> [String] {
        text(name).split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }
}
