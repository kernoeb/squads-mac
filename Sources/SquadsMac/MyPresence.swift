import AppKit
import Foundation

/// What the company sees when they look you up.
///
/// Teams reads your availability off the clients reporting activity for you,
/// and this window is not one of them: the report the Teams web client sends
/// is not open to our token, so colleagues see you offline while this is the
/// only client you have open. What the CLI can do is state an availability
/// outright, the way the menu in Teams does, and that is what this does.
///
/// The service holds that state until something replaces it, so it outlives
/// the process and has to be handed back on the way out.
@MainActor
enum MyPresence {
    /// Say we are here. A failure is not worth a word on screen: the window
    /// works either way, and nobody opens it for the dot.
    static func claim() {
        set("available")
    }

    /// Hand the state back to Teams, waiting for the CLI to say it landed.
    ///
    /// The wait is the point. This runs from `applicationWillTerminate`, where
    /// an async call dies with the process long before it reaches the service,
    /// and the state left behind would say you are available all night.
    ///
    /// Not on the main actor: it holds whichever thread calls it, and that is
    /// the caller's business. The quit calls it from the main one on purpose.
    nonisolated static func release(waitingUpTo cap: DispatchTimeInterval = .seconds(2)) {
        guard let binary = CLI.locate() else { return }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["users", "presence", "--set", "reset"]
        process.environment = CLI.childEnvironment()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            return
        }
        // Capped, because a quit that hangs on a stalled network is worse than
        // a state nobody cleared.
        if done.wait(timeout: .now() + cap) == .timedOut {
            process.terminate()
        }
    }

    /// Follow the machine, not just the app. A sleeping Mac keeps the window
    /// open, so without this a closed lid still says you are available.
    static func followSleep() {
        guard !following else { return }
        following = true

        let centre = NSWorkspace.shared.notificationCenter
        centre.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { release() }
        }
        centre.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { claim() }
        }
    }

    private static var following = false

    private static func set(_ state: String) {
        Task {
            _ = try? await CLI.run(["users", "presence", "--set", state])
        }
    }
}
