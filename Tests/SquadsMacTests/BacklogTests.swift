import Foundation
import Testing

@testable import SquadsMac

@Suite("Picture backlog")
struct BacklogTests {
    /// One picture per number, on a host `Picture` accepts.
    private func picture(_ n: Int) -> Picture {
        Picture(
            src: "https://eu-api.asm.skype.com/v1/objects/\(n)/views/imgo",
            alt: "image \(n)",
            width: 100,
            height: 80
        )!
    }

    @Test("no more than the limit are started at once")
    func limit() {
        var backlog = Backlog<Picture>(limit: 3)
        for n in 0..<10 { backlog.add(picture(n)) }

        var started: [Picture] = []
        while let next = backlog.next() { started.append(next) }

        #expect(started.count == 3)
        #expect(backlog.running == 3)
        #expect(backlog.queued == 7)
    }

    @Test("the one asked for first is the one started first")
    func order() {
        var backlog = Backlog<Picture>(limit: 2)
        for n in 0..<4 { backlog.add(picture(n)) }

        #expect(backlog.next() == picture(0))
        #expect(backlog.next() == picture(1))
        #expect(backlog.next() == nil)
    }

    @Test("a fetch that finishes lets the next one start")
    func handover() {
        var backlog = Backlog<Picture>(limit: 1)
        backlog.add(picture(0))
        backlog.add(picture(1))

        #expect(backlog.next() == picture(0))
        #expect(backlog.next() == nil)

        backlog.finished()
        #expect(backlog.running == 0)
        #expect(backlog.next() == picture(1))
    }

    @Test("nothing starts when nothing is waiting")
    func empty() {
        var backlog = Backlog<Picture>(limit: 3)
        #expect(backlog.next() == nil)
        #expect(backlog.running == 0)
    }

    @Test("a whole chat's pictures drain through the limit")
    func drains() {
        var backlog = Backlog<Picture>(limit: 3)
        for n in 0..<20 { backlog.add(picture(n)) }

        var done: [Picture] = []
        var most = 0
        while done.count < 20 {
            while let next = backlog.next() {
                most = max(most, backlog.running)
                done.append(next)
            }
            backlog.finished()
        }

        #expect(most == 3)
        #expect(done == (0..<20).map(picture))
        #expect(backlog.queued == 0)
    }

    @Test("more reports of finishing than starts cannot go below nothing running")
    func floor() {
        var backlog = Backlog<Picture>(limit: 2)
        backlog.finished()
        backlog.finished()
        #expect(backlog.running == 0)

        backlog.add(picture(0))
        #expect(backlog.next() == picture(0))
    }

    @Test("a limit of nothing still lets one through")
    func degenerate() {
        var backlog = Backlog<Picture>(limit: 0)
        backlog.add(picture(0))
        #expect(backlog.limit == 1)
        #expect(backlog.next() == picture(0))
        #expect(backlog.next() == nil)
    }
}
