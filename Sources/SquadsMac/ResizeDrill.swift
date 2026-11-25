import AppKit

/// Resizes the window on its own, a frame at a time, and writes down what the
/// message list does. Off unless `SQUADS_MAC_RESIZE_DRILL` is set: a resize bug
/// is reproduced without anyone holding the mouse.
@MainActor
enum ResizeDrill {
    static let on = chat != nil

    /// The chat to open and resize over: the variable holds its id.
    static let chat = ProcessInfo.processInfo.environment["SQUADS_MAC_RESIZE_DRILL"]
        .flatMap { $0.isEmpty ? nil : $0 }

    private static var started = false

    /// Starts once, a few seconds after the list is first found, so the chat
    /// the window reopens on has had time to load.
    static func start(watching scroll: NSScrollView) {
        guard on, !started else { return }
        started = true
        Task { @MainActor [weak scroll] in
            try? await Task.sleep(for: .seconds(4))
            // A chat read for the first time can take seconds to arrive, and a
            // sweep over an empty list measures nothing.
            for _ in 0..<40 {
                guard let scroll, let document = scroll.documentView else { return }
                if document.frame.height > scroll.contentView.bounds.height * 2 { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            try? await Task.sleep(for: .seconds(1))
            guard let scroll, let window = scroll.window else { return }
            await run(window: window, scroll: scroll)
            Timing.flushFrames("drill resizing")
            log("done")
        }
    }

    private static func run(window: NSWindow, scroll: NSScrollView) async {
        let start = window.frame.size
        let sweeps: [(String, CGSize, Bool)] = [
            ("width", CGSize(width: 740, height: start.height), false),
            ("height", CGSize(width: start.width, height: 480), false),
            ("both", CGSize(width: 740, height: 480), false),
            ("width scrolled up", CGSize(width: 740, height: start.height), true),
            ("both scrolled up", CGSize(width: 740, height: 480), true),
        ]
        report("before", window: window, scroll: scroll)
        await scrollSweep(scroll)
        Timing.flushFrames("drill before resizing")
        fakeLiveResize()
        let centre = NotificationCenter.default
        for (name, far, scrolledUp) in sweeps {
            if scrolledUp {
                let seen = scroll.documentVisibleRect
                scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, seen.minY - 3000)))
                scroll.reflectScrolledClipView(scroll.contentView)
                try? await Task.sleep(for: .milliseconds(800))
            }
            report("\(name) before", window: window, scroll: scroll)
            resizing = true
            centre.post(name: NSWindow.willStartLiveResizeNotification, object: window)
            window.contentView?.viewWillStartLiveResize()
            for size in steps(from: start, to: far) + steps(from: far, to: start) {
                var frame = window.frame
                // Dragging the bottom-right corner keeps the top edge still.
                frame.origin.y += frame.height - size.height
                frame.size = size
                window.setFrame(frame, display: true)
                try? await Task.sleep(for: .milliseconds(16))
                report(name, window: window, scroll: scroll)
            }
            resizing = false
            window.contentView?.viewDidEndLiveResize()
            centre.post(name: NSWindow.didEndLiveResizeNotification, object: window)
            try? await Task.sleep(for: .milliseconds(1500))
            report("\(name) settled", window: window, scroll: scroll)
        }
    }

    /// Scrolls from the end to the top and back, a frame at a time, the way a
    /// trackpad flick does, and writes down what that cost.
    private static func scrollSweep(_ scroll: NSScrollView) async {
        guard let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let end = max(0, document.frame.height - clip.bounds.height)
        let steps = 90
        Timing.flushFrames("drill before scrolling")
        for i in Array(0...steps) + Array((0...steps).reversed()) {
            let y = end - end * CGFloat(i) / CGFloat(steps)
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            try? await Task.sleep(for: .milliseconds(16))
        }
        Timing.flushFrames("drill scroll sweep")
        try? await Task.sleep(for: .milliseconds(800))
    }

    /// Whether the window should say it is in a live resize, the way it does
    /// while someone drags its corner.
    nonisolated(unsafe) private static var resizing = false

    /// `inLiveResize` is read-only, and AppKit and SwiftUI both read it.
    private static func fakeLiveResize() {
        guard let original = class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.inLiveResize))
        else { return }
        let block: @convention(block) (NSWindow) -> Bool = { _ in ResizeDrill.resizing }
        method_setImplementation(original, imp_implementationWithBlock(block))
    }

    private static func steps(from: CGSize, to: CGSize) -> [CGSize] {
        let count = 60
        return (1...count).map {
            let f = CGFloat($0) / CGFloat(count)
            return CGSize(
                width: from.width + (to.width - from.width) * f,
                height: from.height + (to.height - from.height) * f
            )
        }
    }

    /// Where the list stands: how tall it is, how far its end is below the
    /// viewport, and every scroller on screen, so a second one shows up.
    private static func report(_ label: String, window: NSWindow, scroll: NSScrollView) {
        let document = scroll.documentView?.frame.height ?? 0
        let seen = scroll.documentVisibleRect
        let gap = document - seen.maxY
        let scrollers = shown(in: window.contentView).map { view in
            let frame = view.convert(view.bounds, to: nil)
            let knob = String(format: "%.2f", view.knobProportion)
            return "\(Int(frame.minX))+\(Int(frame.width))x\(Int(frame.height)) knob=\(knob)"
        }
        log("\(label) \(Int(window.frame.width))x\(Int(window.frame.height)) doc=\(Int(document)) top=\(Int(seen.minY)) "
            + "gap=\(Int(gap)) scrollers=[\(scrollers.joined(separator: " "))]")
    }

    private static func shown(in view: NSView?) -> [NSScroller] {
        guard let view, !view.isHidden else { return [] }
        if let scroller = view as? NSScroller, scroller.frame.width > 0 { return [scroller] }
        return view.subviews.flatMap(shown(in:))
    }

    private static func log(_ line: String) {
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        FileHandle.standardError.write(Data("[drill] \(ms) \(line)\n".utf8))
    }
}
