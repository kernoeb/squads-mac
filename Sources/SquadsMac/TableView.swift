import SwiftUI

/// A table somebody sent, drawn in the theme's colours rather than the sender's.
struct TableView: View {
    let rows: [[HTMLBlock.Cell]]
    let theme: Theme
    let album: [Picture]

    var body: some View {
        let columns = rows.first?.count ?? 0
        TableLayout(columns: columns) {
            ForEach(0..<rows.count * columns, id: \.self) { at in
                let (row, column) = at.quotientAndRemainder(dividingBy: columns)
                cell(rows[row][column])
                    .overlay(alignment: .trailing) {
                        if column < columns - 1 { line.frame(width: 1) }
                    }
                    .overlay(alignment: .bottom) {
                        if row < rows.count - 1 { line.frame(height: 1) }
                    }
            }
        }
        .clipShape(Self.box)
        .overlay(Self.box.strokeBorder(theme.dim.opacity(0.3)))
        .padding(.vertical, 2)
    }

    private func cell(_ cell: HTMLBlock.Cell) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(cell.blocks) { block in
                BlockView(block: block, theme: theme, album: album)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.dim.opacity(cell.header ? 0.14 : 0))
    }

    private var line: some View { Rectangle().fill(theme.dim.opacity(0.3)) }
    private static let box = RoundedRectangle(cornerRadius: 6, style: .continuous)
}

/// Columns as wide as their content. `Grid` cannot do this: a cell that fills
/// its frame, which the lines need, makes it share the width out equally.
struct TableLayout: Layout {
    let columns: Int

    struct Cache {
        var natural: [CGFloat]
        var width: CGFloat?
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        var natural = [CGFloat](repeating: 0, count: columns)
        for (at, cell) in subviews.enumerated() {
            let width = cell.sizeThatFits(.unspecified).width.rounded(.up)
            natural[at % columns] = max(natural[at % columns], width)
        }
        return Cache(natural: natural)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        measure(proposal.width ?? .infinity, subviews, &cache)
        return CGSize(width: cache.widths.reduce(0, +), height: cache.heights.reduce(0, +))
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
    ) {
        measure(bounds.width, subviews, &cache)
        var at = 0
        var y = bounds.minY
        for height in cache.heights {
            var x = bounds.minX
            for width in cache.widths {
                subviews[at].place(
                    at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: width, height: height)
                )
                x += width
                at += 1
            }
            y += height
        }
    }

    private func measure(_ width: CGFloat, _ subviews: Subviews, _ cache: inout Cache) {
        guard cache.width != width else { return }
        cache.width = width
        cache.widths = Self.widths(natural: cache.natural, in: width)
        cache.heights = stride(from: 0, to: subviews.count, by: columns).map { start in
            (0..<columns).map { column in
                subviews[start + column]
                    .sizeThatFits(ProposedViewSize(width: cache.widths[column], height: nil)).height
            }.max() ?? 0
        }
    }

    /// Below this a column is one letter wide, and the table is let overflow.
    private static let narrowest: CGFloat = 44

    /// Short columns keep their width, and the long ones share what is left.
    static func widths(natural: [CGFloat], in available: CGFloat) -> [CGFloat] {
        guard natural.reduce(0, +) > available else { return natural }
        var widths = natural
        var left = available
        var open = Array(natural.indices)
        while !open.isEmpty {
            let share = max(left / CGFloat(open.count), narrowest)
            let short = open.filter { natural[$0] <= share }
            guard !short.isEmpty else {
                for column in open { widths[column] = share.rounded(.down) }
                break
            }
            left -= short.reduce(0) { $0 + natural[$1] }
            open.removeAll(where: short.contains)
        }
        return widths
    }
}
