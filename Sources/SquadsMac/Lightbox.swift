import AppKit
import SwiftUI

/// Which pictures the viewer is showing, if it is open at all.
///
/// Shared the way `Pictures` is: the click comes from a block inside a message
/// row, and the viewer is drawn over the whole window.
@MainActor
final class Lightbox: ObservableObject {
    static let shared = Lightbox()

    /// The pictures of one message, and which of them was clicked.
    struct Album: Equatable {
        let pictures: [Picture]
        let at: Int
        /// Tells one opening from the next. Clicking the same picture again
        /// starts the viewer fresh rather than where it was left.
        let key: Int
    }

    @Published private(set) var showing: Album?

    private var openings = 0

    func open(_ picture: Picture, of pictures: [Picture]) {
        // A picture the message does not list is still worth showing on its own.
        let all = pictures.contains(picture) ? pictures : [picture]
        openings += 1
        showing = Album(pictures: all, at: all.firstIndex(of: picture) ?? 0, key: openings)
    }

    func close() {
        showing = nil
    }
}

extension Lightbox.Album {
    /// The picture `by` along, stopping at either end. Wrapping round would make
    /// the last press of the right arrow look like nothing happened.
    func step(from index: Int, by: Int) -> Int {
        guard !pictures.isEmpty else { return 0 }
        return min(max(index + by, 0), pictures.count - 1)
    }
}

/// How far into a picture the viewer is, and where it has been dragged.
struct Zoom: Equatable {
    /// 1 is the whole picture in view. Bigger is further in.
    var scale: CGFloat = 1
    var offset: CGSize = .zero

    var zoomed: Bool { scale > Self.fit }

    static let fit: CGFloat = 1
    static let most: CGFloat = 12
    /// One notch of the wheel, or one press of + or −.
    static let notch: CGFloat = 1.25

    /// A scale kept between the whole picture and as far in as anyone needs.
    static func kept(_ scale: CGFloat) -> CGFloat {
        min(max(scale, fit), most)
    }

    /// A notch in or out, about the middle. The drag follows the change
    /// actually made, not the one asked for: scrolling on at the limit would
    /// otherwise push it out for ever and pin the picture to an edge coming back.
    func stepped(by factor: CGFloat) -> Zoom {
        let next = Self.kept(scale * factor)
        guard next > Self.fit else { return Zoom() }
        let moved = scale > 0 ? next / scale : 1
        return Zoom(
            scale: next,
            offset: CGSize(width: offset.width * moved, height: offset.height * moved)
        )
    }

    /// What one scroll event multiplies the scale by.
    ///
    /// A wheel reports whole notches, a few to a turn. A trackpad reports
    /// points, dozens of events to one swipe, and a notch each time would go
    /// from fitted to the limit before your fingers had moved.
    static func factor(scroll delta: CGFloat, precise: Bool) -> CGFloat {
        guard precise else { return pow(notch, min(max(delta, -3), 3)) }
        return exp(min(max(delta, -40), 40) / 200)
    }

    /// The picture at the largest size that still fits the space it is given,
    /// and never past its own pixels: a 250px strip blown up to fill a window
    /// is a blur, and some are that small with no larger copy to fetch. Zoom
    /// still goes further, because then you asked for it.
    static func fitted(_ picture: CGSize, in box: CGSize) -> CGSize {
        guard picture.width > 0, picture.height > 0, box.width > 0, box.height > 0 else {
            return .zero
        }
        let ratio = min(box.width / picture.width, box.height / picture.height, 1)
        return CGSize(width: picture.width * ratio, height: picture.height * ratio)
    }

    /// How much of the picture you can actually see. Zoomed past the frame it
    /// is clipped to, that is the frame; smaller than it, the picture itself.
    /// Either way it is centred, because a drag along an axis with nothing
    /// hidden is pinned to nothing.
    static func drawn(_ fitted: CGSize, at scale: CGFloat, in frame: CGSize) -> CGSize {
        CGSize(
            width: min(fitted.width * scale, frame.width),
            height: min(fitted.height * scale, frame.height)
        )
    }

    /// The drag, cut back so the picture cannot be pulled clear of the window.
    /// An axis with nothing hidden does not move at all.
    static func pinned(
        _ offset: CGSize, of fitted: CGSize, at scale: CGFloat, in box: CGSize
    ) -> CGSize {
        let across = max(0, (fitted.width * scale - box.width) / 2)
        let down = max(0, (fitted.height * scale - box.height) / 2)
        return CGSize(
            width: min(max(offset.width, -across), across),
            height: min(max(offset.height, -down), down)
        )
    }
}

/// The keyboard and the wheel, for as long as the viewer is up.
///
/// SwiftUI answers a key press only where the focus is, and the viewer is an
/// overlay over a list and a text field that both hold it. A monitor is asked
/// first, whoever is focused.
@MainActor
final class Keys {
    private var monitor: Any?

    func watch(_ handle: @escaping @MainActor (NSEvent) -> NSEvent?) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .scrollWheel], handler: handle
        )
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// One message's pictures, shown big, with the arrows and the zoom to go
/// through them.
struct LightboxView: View {
    let album: Lightbox.Album

    @State private var index: Int
    @State private var zoom = Zoom()
    @State private var box = CGSize.zero
    @State private var keys = Keys()

    init(album: Lightbox.Album) {
        self.album = album
        _index = State(initialValue: album.at)
    }

    /// The room left round the picture while it fits, so the chrome never sits
    /// on it. Zoomed in, the picture takes the whole window.
    private static let margin: CGFloat = 56

    private var picture: Picture { album.pictures[min(index, album.pictures.count - 1)] }

    private var room: CGSize {
        CGSize(
            width: max(0, box.width - Self.margin * 2),
            height: max(0, box.height - Self.margin * 2)
        )
    }

    var body: some View {
        ZStack {
            scrim
            Stage(picture: picture, room: room, box: box, zoom: $zoom)
                .id(picture.key)
            chrome
        }
        // The window's own title strip is inset out of the content, and without
        // this the picture is measured against a taller box than it is given
        // and sits low.
        .ignoresSafeArea()
        .onAppear {
            want()
            keys.watch(pressed)
        }
        .onDisappear { keys.stop() }
        .onChange(of: index) { _, _ in
            zoom = Zoom()
            want()
        }
    }

    /// Both sizes: the one the row already has paints at once, and the full one
    /// replaces it when it lands.
    private func want() {
        Pictures.shared.want(picture)
        Pictures.shared.want(picture.full)
    }

    private var scrim: some View {
        Color.black.opacity(0.88)
            .contentShape(Rectangle())
            .onTapGesture { Lightbox.shared.close() }
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { box = proxy.size }
                        .onChange(of: proxy.size) { _, size in box = size }
                }
            }
    }

    private var chrome: some View {
        ZStack {
            VStack(spacing: 0) {
                bar
                Spacer(minLength: 0)
            }
            if album.pictures.count > 1 {
                HStack(spacing: 0) {
                    arrow("chevron.left", by: -1)
                    Spacer(minLength: 0)
                    arrow("chevron.right", by: 1)
                }
                .padding(.horizontal, 12)
            }
        }
    }

    /// Kept to the right: the window's close, minimise and zoom buttons are on
    /// the left of the same strip.
    private var bar: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            if album.pictures.count > 1 {
                Text("\(index + 1) of \(album.pictures.count)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.trailing, 6)
            }
            button("minus.magnifyingglass", help: "Zoom out (−)") { step(by: 1 / Zoom.notch) }
            button("arrow.up.left.and.down.right.magnifyingglass", help: "Fit (0)") { zoom = Zoom() }
            button("plus.magnifyingglass", help: "Zoom in (+)") { step(by: Zoom.notch) }
            button("xmark", help: "Close (esc)") { Lightbox.shared.close() }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    private func arrow(_ symbol: String, by: Int) -> some View {
        let next = album.step(from: index, by: by)
        return button(symbol, help: by < 0 ? "Previous (←)" : "Next (→)") { index = next }
            .opacity(next == index ? 0.25 : 1)
            .disabled(next == index)
    }

    private func button(_ symbol: String, help: String, act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// Zooms about the middle of the window, and lets go of the drag as the
    /// picture comes back to fitting.
    private func step(by factor: CGFloat) {
        zoom = zoom.stepped(by: factor)
    }

    /// Returns nil for anything the viewer handles, so it goes no further.
    private func pressed(_ event: NSEvent) -> NSEvent? {
        if event.type == .scrollWheel {
            guard event.scrollingDeltaY != 0 else { return nil }
            step(by: Zoom.factor(
                scroll: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas
            ))
            return nil
        }
        switch event.keyCode {
        case 53: Lightbox.shared.close()
        case 123, 126: index = album.step(from: index, by: -1)
        case 124, 125: index = album.step(from: index, by: 1)
        default:
            // Nothing with a command key: ⌘W and ⌘0 belong to the window.
            guard !event.modifierFlags.contains(.command) else { return event }
            switch event.charactersIgnoringModifiers {
            case "+", "=": step(by: Zoom.notch)
            case "-", "_": step(by: 1 / Zoom.notch)
            case "0": zoom = Zoom()
            // Swallowed all the same: the reply box behind the viewer still
            // holds the focus, and Return there sends what you typed at a
            // picture.
            default: break
            }
        }
        return nil
    }
}

/// The picture itself: fitted to the space it is given, and dragged about once
/// it is zoomed past that.
private struct Stage: View {
    let picture: Picture
    /// Where the picture fits while it is not zoomed.
    let room: CGSize
    /// The whole window, which is what a zoomed picture is drawn across.
    let box: CGSize
    @Binding var zoom: Zoom

    @ObservedObject private var full: Pictures.Slot
    /// The size the row drew. Already here, so the viewer paints at once rather
    /// than showing a spinner over a picture you are looking at.
    @ObservedObject private var quick: Pictures.Slot

    @MainActor
    init(picture: Picture, room: CGSize, box: CGSize, zoom: Binding<Zoom>) {
        self.picture = picture
        self.room = room
        self.box = box
        _zoom = zoom
        _full = ObservedObject(wrappedValue: Pictures.shared.slot(of: picture.full))
        _quick = ObservedObject(wrappedValue: Pictures.shared.slot(of: picture))
    }

    /// The pinch in progress. Held apart from the committed scale so letting go
    /// mid-gesture cannot leave the picture somewhere nobody asked for.
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag = CGSize.zero

    var body: some View {
        if let image = best {
            shown(image)
        } else if case .failed = full.state, case .failed = quick.state {
            Text("🖼 \(picture.alt)")
                .font(.system(size: 13.5))
                .foregroundStyle(.white.opacity(0.7))
        } else {
            ProgressView().controlSize(.large).tint(.white)
        }
    }

    /// The full size once it is here, and what the row drew until then.
    private var best: NSImage? {
        if case .ready(let image) = full.state { return image }
        if case .ready(let image) = quick.state { return image }
        return nil
    }

    private func shown(_ image: NSImage) -> some View {
        let fitted = Zoom.fitted(image.size, in: room)
        let scale = Zoom.kept(zoom.scale * pinch)
        let shift = Zoom.pinned(
            CGSize(width: zoom.offset.width + drag.width, height: zoom.offset.height + drag.height),
            of: fitted, at: scale, in: box
        )
        // Clipped to the whole window once zoomed, so the picture grows across
        // the app rather than staying inside the box it fitted in.
        let frame = scale > Zoom.fit ? box : fitted
        return Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: fitted.width, height: fitted.height)
            .scaleEffect(scale)
            .offset(shift)
            .frame(width: frame.width, height: frame.height)
            .clipped()
            .accessibilityLabel(picture.alt)
            // The mouse is taken by the picture you can see, not by the frame
            // it is clipped to: zoomed in, that frame is the whole window, and
            // it would swallow the click beside the picture that closes it.
            .overlay {
                let drawn = Zoom.drawn(fitted, at: scale, in: frame)
                Color.clear
                    .frame(width: drawn.width, height: drawn.height)
                    .contentShape(Rectangle())
                    .gesture(pull(fitted: fitted))
                    .simultaneousGesture(squeeze)
                    .onTapGesture(count: 2) { toggle(fitted: fitted, image: image.size) }
            }
    }

    private func pull(fitted: CGSize) -> some Gesture {
        DragGesture()
            .updating($drag) { value, state, _ in state = value.translation }
            .onEnded { value in
                zoom.offset = Zoom.pinned(
                    CGSize(
                        width: zoom.offset.width + value.translation.width,
                        height: zoom.offset.height + value.translation.height
                    ),
                    of: fitted, at: zoom.scale, in: box
                )
            }
    }

    private var squeeze: some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { value in
                zoom.scale = Zoom.kept(zoom.scale * value.magnification)
                if zoom.scale == Zoom.fit { zoom.offset = .zero }
            }
    }

    /// Double click: the whole picture, or its own pixels. A picture already
    /// smaller than the stage has nothing to go to, so it goes to twice.
    private func toggle(fitted: CGSize, image: CGSize) {
        guard !zoom.zoomed else {
            zoom = Zoom()
            return
        }
        let actual = fitted.width > 0 ? image.width / fitted.width : 2
        zoom.scale = Zoom.kept(max(actual, 2))
    }
}
