import Foundation
import Testing

@testable import SquadsMac

@Suite("Selectable rows")
@MainActor
struct SelectionLatchTests {
    /// A row, as the latch sees one: an id and a way to take it back.
    private final class Row {
        let id: String
        var selectable = true
        init(_ id: String) { self.id = id }
    }

    private func hover(_ row: Row, on latch: SelectionLatch) {
        row.selectable = true
        latch.take(row.id) { row.selectable = false }
    }

    @Test("the oldest row gives its selection up once the depth is passed")
    func dropsTheOldest() {
        let latch = SelectionLatch()
        let rows = (0...SelectionLatch.depth).map { Row("\($0)") }
        for row in rows { hover(row, on: latch) }
        let rest = rows.dropFirst().allSatisfy { $0.selectable }
        #expect(rows.first?.selectable == false)
        #expect(rest)
        #expect(latch.held == SelectionLatch.depth)
    }

    @Test("a row pointed at again keeps it, and outlives one older than it")
    func renews() {
        let latch = SelectionLatch()
        let rows = (0..<SelectionLatch.depth).map { Row("\($0)") }
        for row in rows { hover(row, on: latch) }
        hover(rows[0], on: latch)
        hover(Row("new"), on: latch)
        #expect(rows[0].selectable)
        #expect(rows[1].selectable == false)
    }

    @Test("the pointer resting on one row does not move the others along")
    func staysPutWhileTheRowIsTheSame() {
        let latch = SelectionLatch()
        let rows = (0..<SelectionLatch.depth).map { Row("\($0)") }
        for row in rows { hover(row, on: latch) }
        for _ in 0..<10 { hover(rows[SelectionLatch.depth - 1], on: latch) }
        let all = rows.allSatisfy { $0.selectable }
        #expect(all)
        #expect(latch.held == SelectionLatch.depth)
    }

    @Test("another chat starts empty, rather than reaching into rows that are gone")
    func clears() {
        let latch = SelectionLatch()
        let row = Row("1")
        hover(row, on: latch)
        latch.clear()
        #expect(latch.held == 0)
        // Cleared, not dropped: the row is gone, and nothing was asked of it.
        #expect(row.selectable)
    }
}
