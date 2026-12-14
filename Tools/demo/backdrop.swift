// A gradient window for Tools/demo.sh to put behind the app, so the glass has
// something to blur and the capture shows nothing of the desktop.
// Prints, in screen points from the top left: where the app window goes
// (x y), then the area to capture (x y width height). Runs until killed.
import AppKit

let size = CGSize(width: 1100, height: 720)
let margin: CGFloat = 56

final class Gradient: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSGradient(colors: [
            NSColor(srgbRed: 0.16, green: 0.22, blue: 0.48, alpha: 1),
            NSColor(srgbRed: 0.42, green: 0.25, blue: 0.62, alpha: 1),
            NSColor(srgbRed: 0.85, green: 0.45, blue: 0.55, alpha: 1),
        ])?.draw(in: bounds, angle: -35)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let visible = NSScreen.main!.visibleFrame
let frame = CGRect(
    x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded(),
    width: size.width, height: size.height
)
let back = frame.insetBy(dx: -margin, dy: -margin)
let top = NSScreen.screens[0].frame.height
print(Int(frame.minX), Int(top - frame.maxY), Int(back.minX), Int(top - back.maxY), Int(back.width), Int(back.height))
fflush(stdout)

let window = NSWindow(contentRect: back, styleMask: .borderless, backing: .buffered, defer: false)
window.contentView = Gradient()
window.hasShadow = false
window.orderFrontRegardless()
app.run()
