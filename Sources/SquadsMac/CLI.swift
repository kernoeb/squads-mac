import Foundation

/// Finds `squads-cli` and runs the short one-shot commands: the chat list, a
/// conversation, who you are. The long-lived watch process lives in `Stream`.
enum CLI {
    enum Failure: LocalizedError {
        case notFound
        case launch(String)
        case exited(Int32, String)
        case noJSON

        var errorDescription: String? {
            switch self {
            case .notFound:
                return """
                squads-cli not found. Set SQUADS_CLI_BIN to a build, or install it \
                to ~/.local/bin/squads-cli.
                """
            case .launch(let why):
                return "could not start squads-cli: \(why)"
            case .exited(let code, let why):
                return why.isEmpty ? "squads-cli exited with code \(code)" : why
            case .noJSON:
                return "squads-cli printed no JSON"
            }
        }
    }

    /// The env var wins so a development build can be pointed at a branch
    /// without reinstalling anything.
    static func locate() -> URL? {
        var candidates: [URL] = []
        if let override = ProcessInfo.processInfo.environment["SQUADS_CLI_BIN"], !override.isEmpty {
            candidates.append(URL(filePath: override))
        }
        if let bundled = Bundle.main.url(forResource: "squads-cli", withExtension: nil) {
            candidates.append(bundled)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        candidates.append(home.appending(path: ".local/bin/squads-cli"))
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Runs the CLI to completion and hands back stdout. `input` is fed on
    /// stdin, which is how a message body gets past every quoting rule there is.
    ///
    /// Nothing here waits on a thread. A wait would hold a thread of the
    /// cooperative pool — there are only as many as the machine has cores — and
    /// the work that would end the wait needs one of them too.
    static func run(_ arguments: [String], input: String? = nil) async throws -> String {
        guard let binary = locate() else { throw Failure.notFound }

        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.environment = childEnvironment()

        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let feed = input.map { _ in Pipe() }
        process.standardInput = feed ?? FileHandle.nullDevice

        // Both pipes are read as the child fills them: reading one to the end
        // first stalls against a child that has filled the other.
        let finished = try await withCheckedThrowingContinuation { continuation in
            let run = Run { continuation.resume(with: $0) }
            drain(out.fileHandleForReading, as: .out, into: run)
            drain(err.fileHandleForReading, as: .err, into: run)
            process.terminationHandler = { child in
                child.terminationHandler = nil
                run.exited(child.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                process.terminationHandler = nil
                run.failed(Failure.launch(error.localizedDescription))
                return
            }
            // Written off to the side: a body bigger than the pipe buffer would
            // stall here while the child is still waiting to be read from.
            if let feed, let input {
                side.async {
                    try? feed.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                    try? feed.fileHandleForWriting.close()
                }
            }
        }

        let stdout = String(decoding: finished.out, as: UTF8.self)
        guard finished.status == 0 else {
            throw Failure.exited(finished.status, complaint(String(decoding: finished.err, as: UTF8.self)))
        }
        return stdout
    }

    /// Where work that has to block goes. A queue of the app's own rather than
    /// `DispatchQueue.global`, which is shared and no wider than the machine's
    /// cores.
    private static let side = DispatchQueue(label: "squads-mac.cli", attributes: .concurrent)

    /// Reads a pipe as the child writes to it, and reports the end of it. The
    /// handler runs on Foundation's own queue and never waits: the source only
    /// fires when there are bytes or the writer has gone.
    private static func drain(_ handle: FileHandle, as pipe: Run.Source, into run: Run) {
        handle.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                run.ended()
                return
            }
            run.took(chunk, from: pipe)
        }
    }

    /// One run's three answers — stdout, stderr, and the exit status — gathered
    /// from whichever queue reports first, and handed over once all three are in.
    private final class Run: @unchecked Sendable {
        enum Source { case out, err }

        struct Finished {
            var out: Data
            var err: Data
            var status: Int32
        }

        private let lock = NSLock()
        private var out = Data()
        private var err = Data()
        private var status: Int32 = 0
        /// Both pipes at end of file, and the child gone.
        private var outstanding = 3
        private var resume: ((Result<Finished, Error>) -> Void)?

        init(_ resume: @escaping (Result<Finished, Error>) -> Void) {
            self.resume = resume
        }

        func took(_ chunk: Data, from pipe: Source) {
            lock.lock()
            defer { lock.unlock() }
            switch pipe {
            case .out: out.append(chunk)
            case .err: err.append(chunk)
            }
        }

        func ended() { settle { } }

        func exited(_ code: Int32) { settle { self.status = code } }

        /// The child never started, so the rest will never report.
        func failed(_ error: Error) {
            lock.lock()
            let hand = resume
            resume = nil
            lock.unlock()
            hand?(.failure(error))
        }

        /// Hands over once, when the last of the three has reported.
        private func settle(_ note: () -> Void) {
            lock.lock()
            note()
            outstanding -= 1
            let hand = outstanding == 0 ? resume : nil
            if hand != nil { resume = nil }
            let finished = Finished(out: out, err: err, status: status)
            lock.unlock()
            hand?(.success(finished))
        }
    }

    static func json<T: Decodable & Sendable>(_ type: T.Type, _ arguments: [String]) async throws -> T {
        let body = try jsonBody(of: await run(["--format", "json"] + arguments))
        guard let data = body.data(using: .utf8) else { throw Failure.noJSON }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// `squads-cli` writes tracing warnings to stdout above the JSON, so the
    /// payload starts at the first line that opens an array or an object.
    static func jsonBody(of stdout: String) throws -> String {
        let lines = stdout.split(separator: "\n", omittingEmptySubsequences: false)
        guard let start = lines.firstIndex(where: { line in
            let head = line.drop { $0 == " " || $0 == "\t" }.first
            return head == "[" || head == "{"
        }) else {
            throw Failure.noJSON
        }
        return lines[start...].joined(separator: "\n")
    }

    /// Whether a failed command failed for want of a token. Every command that
    /// needs the account fails with this same line, so the chat list doubles as
    /// the sign-in check and saves a round trip.
    ///
    /// The renewal failures are the same answer from an older CLI, or from a
    /// token that died between the check and the request: `invalid_grant` is
    /// Microsoft saying the refresh token is finished, whatever the wording
    /// around it.
    ///
    /// A 401 is the Teams token refused while the Graph one still works:
    /// `auth status` says signed in and `auth refresh` does not cure it.
    static func saysSignedOut(_ complaint: String) -> Bool {
        complaint.contains("Not authenticated")
            || complaint.contains("invalid_grant")
            || complaint.contains("Failed to renew refresh token")
            || complaint.contains("401 Unauthorized")
    }

    /// The error worth showing. The CLI puts an update banner on stderr on
    /// every run, and that is never why a command failed.
    private static func complaint(_ stderr: String) -> String {
        stderr
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { line in
                !line.isEmpty
                    && !line.contains("Update available")
                    && !line.contains("squads-cli update")
            }
            .map(stripANSI) ?? ""
    }

    /// The CLI colours its output whether or not it is talking to a terminal.
    static func stripANSI(_ text: String) -> String {
        var out = ""
        var inEscape = false
        for c in text {
            if inEscape {
                // A CSI sequence ends at the first letter.
                if c.isLetter { inEscape = false }
            } else if c == "\u{1B}" {
                inEscape = true
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// A launched app inherits almost no PATH, and the CLI shells out to
    /// `security` for the keychain.
    static func childEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extras = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let existing = env["PATH"].map { $0.split(separator: ":").map(String.init) } ?? []
        var seen = Set<String>()
        env["PATH"] = (extras + existing).filter { seen.insert($0).inserted }.joined(separator: ":")
        return env
    }
}

/// The two timestamp shapes the CLI hands back: RFC 3339 on the event stream,
/// and Teams' own with seven fractional digits on a fetched message.
enum Timestamp {
    static func parse(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let normalised = trimFraction(text)
        return withFraction.date(from: normalised)
            ?? ISO8601DateFormatter().date(from: normalised)
    }

    /// The compose time Teams put in a message id, which numbers every message
    /// with the millisecond it was written. Nil for anything else.
    ///
    /// This is the only Teams time a message on the push stream carries: the
    /// CLI stamps `time` with its own clock as it prints the line, so a
    /// reconnect gives yesterday's backlog today's timestamps.
    static func inMessageID(_ id: String) -> Date? {
        guard let ms = Int64(id), ms > 1_000_000_000_000, ms < 100_000_000_000_000 else {
            return nil
        }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    /// `ISO8601DateFormatter` reads exactly three fractional digits and rejects
    /// the seven Teams sends.
    static func trimFraction(_ text: String) -> String {
        guard let dot = text.firstIndex(of: ".") else { return text }
        let after = text.index(after: dot)
        let digits = text[after...].prefix { $0.isNumber }
        guard digits.count > 3 else { return text }
        let tail = text[text.index(after, offsetBy: digits.count)...]
        return String(text[..<after]) + digits.prefix(3) + tail
    }
}
