import Foundation
import Testing

@testable import SquadsMac

@Suite("Picture viewer")
struct LightboxTests {
    /// One picture per number, on a host `Picture` accepts.
    private func picture(_ n: Int) -> Picture {
        Picture(
            src: "https://eu-api.asm.skype.com/v1/objects/\(n)/views/imgo",
            alt: "image \(n)",
            width: 100,
            height: 80
        )!
    }

    @Test("the arrows stop at both ends rather than wrapping round")
    func stepsWithinTheAlbum() {
        let album = Lightbox.Album(pictures: (0..<3).map(picture), at: 0, key: 1)
        #expect(album.step(from: 0, by: -1) == 0)
        #expect(album.step(from: 0, by: 1) == 1)
        #expect(album.step(from: 2, by: 1) == 2)
        #expect(album.step(from: 1, by: -1) == 0)
    }

    @Test("opening starts on the picture that was clicked")
    @MainActor
    func opensOnTheOneClicked() {
        let all = (0..<3).map(picture)
        let lightbox = Lightbox()
        lightbox.open(all[2], of: all)
        #expect(lightbox.showing?.at == 2)
        #expect(lightbox.showing?.pictures == all)
        lightbox.close()
        #expect(lightbox.showing == nil)
    }

    /// The view holds where it is and how far in it is zoomed. Reopening has to
    /// be a new album, or SwiftUI keeps the state of the last one.
    @Test("each opening is told from the last")
    @MainActor
    func eachOpeningIsNew() {
        let all = (0..<2).map(picture)
        let lightbox = Lightbox()
        lightbox.open(all[0], of: all)
        let first = lightbox.showing?.key
        lightbox.open(all[0], of: all)
        #expect(first != nil)
        #expect(lightbox.showing?.key != first)
    }

    @Test("a picture the message does not list still opens on its own")
    @MainActor
    func opensAStranger() {
        let lightbox = Lightbox()
        lightbox.open(picture(9), of: [picture(0)])
        #expect(lightbox.showing?.pictures == [picture(9)])
        #expect(lightbox.showing?.at == 0)
    }

    @Test("a picture is fitted to the space, and a small one is left alone")
    func fitsToTheStage() {
        let box = CGSize(width: 800, height: 600)
        let wide = Zoom.fitted(CGSize(width: 1600, height: 600), in: box)
        #expect(wide == CGSize(width: 800, height: 300))

        let tall = Zoom.fitted(CGSize(width: 600, height: 1800), in: box)
        #expect(tall == CGSize(width: 200, height: 600))

        // Blown up it is only a blur, and some pictures have no larger copy.
        let tiny = Zoom.fitted(CGSize(width: 40, height: 20), in: box)
        #expect(tiny == CGSize(width: 40, height: 20))

        #expect(Zoom.fitted(.zero, in: box) == .zero)
    }

    @Test("the zoom never goes below the whole picture, nor past the limit")
    func keepsTheScale() {
        #expect(Zoom.kept(0.2) == Zoom.fit)
        #expect(Zoom.kept(2) == 2)
        #expect(Zoom.kept(400) == Zoom.most)
    }

    /// A trackpad sends dozens of events to one swipe, so the notch a wheel
    /// turn is worth would take it from fitted to the limit at once.
    @Test("a trackpad zooms far slower than a wheel notch")
    func zoomsBySource() {
        #expect(Zoom.factor(scroll: 1, precise: false) == Zoom.notch)
        #expect(Zoom.factor(scroll: -1, precise: false) < 1)
        // A whole swipe of a trackpad, one event at a time, is still a nudge.
        #expect(Zoom.factor(scroll: 6, precise: true) < 1.05)
        #expect(Zoom.factor(scroll: 6, precise: true) > 1)
        #expect(Zoom.factor(scroll: -6, precise: true) < 1)
        // A flick nobody meant cannot jump the whole range either way.
        #expect(Zoom.factor(scroll: 900, precise: false) < 2)
        #expect(Zoom.factor(scroll: 900, precise: true) < 1.3)
    }

    /// Zoomed in, the picture is clipped to the whole window. The mouse has to
    /// belong to what you can see, or the click beside it that closes the
    /// viewer lands on the picture instead.
    @Test("only the visible picture takes the mouse")
    func takesTheMouseWhereItIsDrawn() {
        let frame = CGSize(width: 800, height: 600)
        let fitted = CGSize(width: 800, height: 300)
        #expect(Zoom.drawn(fitted, at: 1, in: fitted) == fitted)
        // Twice in: it fills the width, and half the height is still scrim.
        #expect(Zoom.drawn(fitted, at: 2, in: frame) == CGSize(width: 800, height: 600))
        #expect(Zoom.drawn(fitted, at: 1.5, in: frame) == CGSize(width: 800, height: 450))
    }

    /// The drag is scaled along with the picture, so what you were looking at
    /// stays under the pointer. A scale the limit refused must not move it.
    @Test("zooming on at the limit does not push the drag away")
    func holdsTheDragAtTheLimit() {
        let far = Zoom(scale: Zoom.most, offset: CGSize(width: 300, height: 0))
        #expect(far.stepped(by: Zoom.notch) == far)

        let half = Zoom(scale: 2, offset: CGSize(width: 100, height: 40))
        let doubled = half.stepped(by: 2)
        #expect(doubled.scale == 4)
        #expect(doubled.offset == CGSize(width: 200, height: 80))

        // All the way back out is the whole picture, centred again.
        #expect(half.stepped(by: 0.1) == Zoom())
    }

    @Test("a picture cannot be dragged clear of the window")
    func pinsTheDrag() {
        let box = CGSize(width: 800, height: 600)
        let fitted = CGSize(width: 800, height: 300)

        // Nothing is hidden at all, so neither axis moves.
        let still = Zoom.pinned(CGSize(width: 500, height: 500), of: fitted, at: 1, in: box)
        #expect(still == .zero)

        // Twice in: 400 hidden across, nothing down, since 600 still fits 600.
        let wide = Zoom.pinned(CGSize(width: 900, height: 900), of: fitted, at: 2, in: box)
        #expect(wide == CGSize(width: 400, height: 0))

        let back = Zoom.pinned(CGSize(width: -900, height: 0), of: fitted, at: 2, in: box)
        #expect(back == CGSize(width: -400, height: 0))

        // A drag that stays inside what is hidden is kept as it is.
        let inside = Zoom.pinned(CGSize(width: 100, height: 0), of: fitted, at: 2, in: box)
        #expect(inside == CGSize(width: 100, height: 0))
    }

    /// Teams caps the view a message names at 800px across. The row never
    /// notices; the viewer draws it four times that size.
    @Test("the viewer asks Teams for the picture at its own size")
    func asksForTheFullSize() {
        let inline = picture(0)
        #expect(inline.full.url.absoluteString
            == "https://eu-api.asm.skype.com/v1/objects/0/views/imgpsh_fullsize_anim")
        #expect(inline.full.alt == inline.alt)
        // Its own cached file, so the two sizes cannot overwrite each other.
        #expect(inline.full.key != inline.key)
        // Already the full size: asking again changes nothing.
        #expect(inline.full.full == inline.full)
    }

    @Test("a picture that is not a Teams object has no other size")
    func leavesOtherHostsAlone() {
        let emote = Picture(
            src: "https://statics.teams.cdn.office.net/evergreen-assets/x/20_f.png",
            alt: "smile", width: 20, height: 20
        )
        #expect(emote == nil)

        let odd = Picture(
            src: "https://eu-api.asm.skype.com/v1/objects/0/content/imgo",
            alt: "x", width: nil, height: nil
        )!
        #expect(odd.full == odd)
    }

    @Test("the album is every picture of the message, quoted ones included")
    func walksTheBlocks() {
        let blocks = [
            HTMLBlock(id: 0, kind: .quote("Someone", [HTMLBlock(id: 0, kind: .image(picture(0)))])),
            HTMLBlock(id: 1, kind: .paragraph([.plain("look")])),
            HTMLBlock(id: 2, kind: .image(picture(1))),
            HTMLBlock(id: 3, kind: .image(picture(2))),
        ]
        #expect(HTMLBlock.pictures(in: blocks) == [picture(0), picture(1), picture(2)])
        #expect(HTMLBlock.pictures(in: []).isEmpty)
    }
}
