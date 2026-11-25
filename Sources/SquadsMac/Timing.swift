import Foundation

/// Stopwatch for startup, off unless `SQUADS_MAC_TIMING` is set. Every step of
/// `Session.begin` is a CLI process plus a network round trip, and only real
/// numbers say which one is the slow part.
enum Timing {
    static let on = ProcessInfo.processInfo.environment["SQUADS_MAC_TIMING"] != nil

    private static let start = ContinuousClock.now

    /// Runs `work`, then prints how long it took and when it ended, counted
    /// from the first step, so overlapping steps can be told apart.
    static func step<T>(
        _ label: String,
        isolation: isolated (any Actor)? = #isolation,
        _ work: () async throws -> T
    ) async rethrows -> T {
        guard on else { return try await work() }
        let began = ContinuousClock.now
        let value = try await work()
        note(label, took: began.duration(to: .now))
        return value
    }

    static func note(_ label: String, took: Duration) {
        guard on else { return }
        let since = start.duration(to: .now)
        FileHandle.standardError.write(
            Data("[timing] \(label) \(ms(took))ms (at \(ms(since))ms)\n".utf8)
        )
    }

    /// A point in time rather than a span, for following a sequence: which of
    /// two states the window was in, and for how long.
    static func mark(_ label: @autoclosure () -> String) {
        guard on else { return }
        FileHandle.standardError.write(
            Data("[timing] \(label()) (at \(ms(start.duration(to: .now)))ms)\n".utf8)
        )
    }

    private static func ms(_ duration: Duration) -> String {
        String(format: "%.0f", Double(duration.components.attoseconds) / 1e15
            + Double(duration.components.seconds) * 1000)
    }
}

/// Click-to-paint, on with the same env var. A state change is not what the
/// user sees: the number that matters runs from the tap to the frame the
/// window actually draws.
extension Timing {
    @MainActor private static var clicked: ContinuousClock.Instant?
    @MainActor private static var redrawn: ContinuousClock.Instant?
    @MainActor private static var watching = false

    /// Starts the clock. Called from the tap, before anything changes.
    @MainActor
    static func click() {
        guard on else { return }
        clicked = .now
        redrawn = nil
        watchFrames()
    }

    /// The list has been rebuilt with the new selection. The frame carrying it
    /// is the one the run loop commits next.
    @MainActor
    static func drawn() {
        guard clicked != nil, redrawn == nil else { return }
        redrawn = .now
    }

    /// Reports once Core Animation has committed. Order 3,000,000 puts this
    /// after CA's own commit observer, so the frame is on screen by then.
    @MainActor
    private static func watchFrames() {
        guard !watching else { return }
        watching = true
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 3_000_000
        ) { _, _ in
            MainActor.assumeIsolated {
                guard let built = redrawn, let began = clicked else { return }
                clicked = nil
                redrawn = nil
                note("click to list rebuilt", took: began.duration(to: built))
                note("click to highlight", took: began.duration(to: .now))
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
}

/// Frame times, on with the same env var. A share of a profile does not say
/// whether scrolling is smooth; the gap between frames does.
extension Timing {
    @MainActor private static var lastFrame: ContinuousClock.Instant?
    @MainActor private static var frames = 0
    @MainActor private static var slow = 0
    @MainActor private static var worst = Duration.zero

    /// Called once per drawn frame. A frame over 20ms is a dropped one at 60Hz.
    @MainActor
    static func frame() {
        guard on else { return }
        let now = ContinuousClock.now
        defer { lastFrame = now }
        guard let last = lastFrame else { return }
        let gap = last.duration(to: now)
        // A pause between bursts of scrolling is not a dropped frame.
        guard gap < .milliseconds(400) else { return }
        frames += 1
        if gap > .milliseconds(20) { slow += 1 }
        if gap > worst { worst = gap }
        guard frames >= 120 else { return }
        mark("frames \(frames), slow \(slow), worst \(msOf(worst))ms")
        frames = 0
        slow = 0
        worst = .zero
    }

    /// Writes the frames counted so far under a name and starts again, so a
    /// drill can say what one phase cost.
    @MainActor
    static func flushFrames(_ label: String) {
        guard on else { return }
        mark("\(label): frames \(frames), slow \(slow), worst \(msOf(worst))ms")
        frames = 0
        slow = 0
        worst = .zero
    }

    private static func msOf(_ duration: Duration) -> String {
        String(format: "%.1f", Double(duration.components.attoseconds) / 1e15
            + Double(duration.components.seconds) * 1000)
    }
}

/// How many times a view rebuilt, on with the same env var. A face landing
/// should redraw that face; a count is the only thing that says whether it did.
extension Timing {
    @MainActor private static var bodies: [String: Int] = [:]

    /// Called from a view's body. Cheap enough to leave in: one dictionary bump
    /// when the env var is set, and a branch when it is not.
    @MainActor
    static func drew(_ what: String) {
        guard on else { return }
        bodies[what, default: 0] += 1
    }

    /// Prints the counts since the last tally and starts again. Called when a
    /// batch of faces has finished landing, which is the burst worth counting.
    @MainActor
    static func tally(_ label: String) {
        guard on, !bodies.isEmpty else { return }
        let counts = bodies.sorted { $0.key < $1.key }
            .map { "\($0.key) \($0.value)" }
            .joined(separator: ", ")
        FileHandle.standardError.write(Data("[timing] \(label): \(counts)\n".utf8))
        bodies = [:]
    }
}

