import AppKit
import Foundation

/// One line of the login stream.
enum LoginEvent: Sendable, Equatable {
    case code(DeviceCode)
    case authenticated

    static func decode(_ line: String) -> LoginEvent? {
        struct Line: Decodable {
            let event: String
            let user_code: String?
            let verification_url: String?
        }
        guard let data = line.data(using: .utf8),
              let raw = try? JSONDecoder().decode(Line.self, from: data)
        else { return nil }

        switch raw.event {
        case "device_code":
            guard let user = raw.user_code, let url = raw.verification_url else { return nil }
            return .code(DeviceCode(user: user, url: url))
        case "authenticated":
            return .authenticated
        default:
            return nil
        }
    }
}

/// What Microsoft wants typed in, and where.
struct DeviceCode: Sendable, Equatable {
    var user: String
    var url: String
}

/// The device-code sign-in, driven from the window.
///
/// `squads-cli --format json auth login` prints the code, waits for Microsoft
/// to say you authorised it, and stores the token. It opens no browser of its
/// own in this mode, so the buttons here are the only way through.
@MainActor
final class SignIn: ObservableObject {
    enum Step: Equatable {
        case idle
        /// Asking Microsoft for a code. Nothing to show yet.
        case starting
        case waiting(DeviceCode)
        case done
        case failed(String)
    }

    @Published private(set) var step: Step = .idle
    /// Set by the copy button, cleared when the code changes.
    @Published private(set) var copied = false

    private var attempt: Task<Void, Never>?
    private var process: Process?

    /// Starts a login, and reports through `finished` once the token is
    /// stored. Nothing else here can tell the rest of the app to reload.
    func begin(finished: @escaping @MainActor () -> Void) {
        guard attempt == nil else { return }
        copied = false
        step = .starting
        attempt = Task { [weak self] in
            await self?.run(finished: finished)
            // Not after a cancel: `begin` may already have put a new login here.
            guard !Task.isCancelled else { return }
            self?.attempt = nil
        }
    }

    /// Kills the login child. The code it printed is then dead: a new attempt
    /// asks Microsoft for another one.
    func cancel() {
        attempt?.cancel()
        attempt = nil
        process?.terminate()
        process = nil
        step = .idle
    }

    /// The token was stored, but the chats still refuse it. Said here, or the
    /// screen keeps saying it is loading them.
    func refused(_ why: String) {
        guard step == .done else { return }
        step = .failed("Signed in, but Teams still refuses the token: \(why)")
    }

    /// The chats came in. A token that dies later needs a new sign-in, not
    /// the message above.
    func settled() {
        if step == .done { step = .idle }
    }

    func copyCode() {
        guard case .waiting(let code) = step else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code.user, forType: .string)
        copied = true
    }

    /// Opens the Microsoft page. The code is copied on the way out, because
    /// the page asks for it as its first question.
    func openBrowser() {
        guard case .waiting(let code) = step, let url = URL(string: code.url) else { return }
        copyCode()
        NSWorkspace.shared.open(url)
    }

    private func run(finished: @escaping @MainActor () -> Void) async {
        guard let binary = CLI.locate() else {
            step = .failed(CLI.Failure.notFound.localizedDescription)
            return
        }

        let process = Process()
        process.executableURL = binary
        process.arguments = ["--format", "json", "auth", "login"]
        process.environment = CLI.childEnvironment()

        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            step = .failed(CLI.Failure.launch(error.localizedDescription).localizedDescription)
            return
        }
        self.process = process

        // Read alongside the events: stderr filling its pipe would stall the
        // child, and reading it afterwards would block on a child still alive.
        async let complaint = Self.slurp(err.fileHandleForReading)

        for await event in Self.events(of: out.fileHandleForReading) {
            guard !Task.isCancelled else { break }
            switch event {
            case .code(let code):
                copied = false
                step = .waiting(code)
                // Straight to the browser, as the CLI does. The buttons are
                // for the second try, when the tab was closed or went astray.
                openBrowser()
            case .authenticated:
                step = .done
            }
        }

        await Self.exited(process)
        let stderr = await complaint
        self.process = nil
        guard !Task.isCancelled else { return }

        if case .done = step {
            finished()
            return
        }
        step = .failed(Self.reason(process.terminationStatus, stderr))
    }

    /// Why the login ended without a token. The CLI says it on stderr; an
    /// older one, which does not know the JSON login, says nothing at all.
    nonisolated static func reason(_ status: Int32, _ stderr: String) -> String {
        let complaint = CLI.stripANSI(stderr)
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty && !$0.contains("Update available") && !$0.contains("squads-cli update") }
        if let complaint, !complaint.isEmpty {
            return complaint.replacingOccurrences(of: "Error: ", with: "")
        }
        return status == 0
            ? "squads-cli printed no code. This needs squads-cli 0.5.0 or later."
            : "squads-cli exited with code \(status)"
    }

    /// The login's stdout, line by line, ending when the process closes it.
    private nonisolated static func events(of handle: FileHandle) -> AsyncStream<LoginEvent> {
        AsyncStream { continuation in
            reading.async {
                var buffer = Data()
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    for line in Stream.takeLines(&buffer) {
                        guard let event = LoginEvent.decode(line) else { continue }
                        continuation.yield(event)
                    }
                }
                continuation.finish()
            }
        }
    }

    /// Everything the child put on stderr, ending when it closes the pipe.
    private nonisolated static func slurp(_ handle: FileHandle) async -> String {
        await withCheckedContinuation { (resume: CheckedContinuation<String, Never>) in
            reading.async {
                let data = (try? handle.readToEnd()) ?? Data()
                resume.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
    }

    private nonisolated static func exited(_ process: Process) async {
        await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
            reading.async {
                process.waitUntilExit()
                resume.resume()
            }
        }
    }

    /// The login lasts as long as the person takes, so its two waits never go
    /// on the cooperative pool's threads.
    private nonisolated static let reading = DispatchQueue(
        label: "squads-mac.signin", attributes: .concurrent
    )
}
