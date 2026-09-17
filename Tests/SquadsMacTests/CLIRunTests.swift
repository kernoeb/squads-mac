import Foundation
import Testing

@testable import SquadsMac

/// `CLI.run` against stand-ins for the CLI, so the drain is exercised rather
/// than described. Serialised: `SQUADS_CLI_BIN` is one setting for the process.
@Suite("Running the CLI", .serialized)
struct CLIRunTests {
    private func pointAt(_ binary: String) {
        setenv("SQUADS_CLI_BIN", binary, 1)
    }

    @Test("stdout comes back whole, and stdin is what carries the body")
    func roundTrip() async throws {
        pointAt("/bin/cat")
        let said = try await CLI.run([], input: "one\ntwo\n")
        #expect(said == "one\ntwo\n")
    }

    @Test("a body bigger than the pipe buffer does not stall")
    func bigBody() async throws {
        pointAt("/bin/cat")
        // Well past the 64 KB a pipe holds, so the child has to be read from
        // while it is still being written to.
        let body = String(repeating: "the quick brown fox\n", count: 60_000)
        let said = try await CLI.run([], input: body)
        #expect(said.count == body.count)
    }

    @Test("a failing command reports what it complained about")
    func failure() async throws {
        pointAt("/bin/sh")
        await #expect(throws: CLI.Failure.self) {
            _ = try await CLI.run(["-c", "echo 'that chat is gone' 1>&2; exit 3"])
        }
        do {
            _ = try await CLI.run(["-c", "echo 'that chat is gone' 1>&2; exit 3"])
        } catch let failure as CLI.Failure {
            #expect(failure.errorDescription == "that chat is gone")
        }
    }

    /// The wedge this suite exists for: a chat full of images ran a process each
    /// and every one of them waited on a thread, until there were none left.
    @Test("more runs at once than the machine has threads all finish")
    func manyAtOnce() async throws {
        pointAt("/bin/echo")
        let wanted = 64
        let said = await withTaskGroup(of: String?.self) { group in
            for n in 0..<wanted {
                group.addTask { try? await CLI.run(["line \(n)"]) }
            }
            var all: [String] = []
            for await one in group {
                if let one { all.append(one) }
            }
            return all
        }
        #expect(said.count == wanted)
        #expect(Set(said) == Set((0..<wanted).map { "line \($0)\n" }))
    }

    /// `MyPresence.release()` lives here rather than in a suite of its own: it
    /// runs a CLI of its own, and `SQUADS_CLI_BIN` is one setting for the
    /// process, so the two cannot be pointed at stand-ins side by side.
    @Test("the quit asks the CLI to hand your availability back, and waits")
    func releaseWaitsForTheReset() throws {
        let said = URL.temporaryDirectory.appending(path: "presence-\(UUID().uuidString)")
        pointAt(try standIn("#!/bin/sh\necho \"$@\" > \"\(said.path)\"\n"))
        MyPresence.release()
        // It waited, so the file is written by the time it comes back.
        let arguments = try String(contentsOf: said, encoding: .utf8)
        #expect(arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            == "users presence --set reset")
    }

    /// Off the main actor and with a cap of its own: the wait holds the thread
    /// it runs on, and the real one is two seconds — long enough to starve the
    /// timing tests that need the main thread while it does.
    @Test("a CLI that hangs on the way out does not hold the quit")
    func releaseGivesUp() throws {
        pointAt(try standIn("#!/bin/sh\nsleep 30\n"))
        let started = ContinuousClock.now
        MyPresence.release(waitingUpTo: .milliseconds(200))
        #expect(started.duration(to: .now) < .seconds(2))
    }

    /// An executable script standing in for the CLI.
    private func standIn(_ body: String) throws -> String {
        let path = URL.temporaryDirectory.appending(path: "cli-\(UUID().uuidString).sh")
        try body.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: path.path
        )
        return path.path
    }
}
