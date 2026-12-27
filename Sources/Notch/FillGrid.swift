import SwiftUI

/// Tiles that share the whole width: as many per row as fit at `minItemWidth`, rows as even as possible
/// (4 tiles with room for 3 give 2 + 2), each row filled edge to edge and its tiles equally tall.
nonisolated struct FillGrid: Layout {
    var minItemWidth: CGFloat
    var spacing: CGFloat = 8

    /// Tiles per row, e.g. 5 tiles with room for 3 → [3, 2].
    static func rows(count: Int, width: CGFloat, minItemWidth: CGFloat, spacing: CGFloat) -> [Int] {
        guard count > 0 else { return [] }
        let fitting = min(count, max(1, Int((width + spacing) / (minItemWidth + spacing))))
        let rows = (count + fitting - 1) / fitting
        return (0..<rows).map { count / rows + ($0 < count % rows ? 1 : 0) }
    }

    /// Measured frames by width: an animating panel asks for the same ones many times per frame.
    /// SwiftUI drops the cache (`updateCache`) whenever a tile changes.
    typealias Cache = [CGFloat: [CGRect]]
    func makeCache(subviews: Subviews) -> Cache { [:] }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = [:] }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? CGFloat(subviews.count) * (minItemWidth + spacing) - spacing
        guard width.isFinite, width > 0 else { return .zero }
        let frames = frames(width: width, subviews: subviews, cache: &cache)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        for (view, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews, cache: &cache)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat, subviews: Subviews, cache: inout Cache) -> [CGRect] {
        if let known = cache[width] { return known }
        var out: [CGRect] = [], y: CGFloat = 0
        for columns in Self.rows(count: subviews.count, width: width, minItemWidth: minItemWidth, spacing: spacing) {
            let w = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
            let row = subviews[out.count..<out.count + columns]
            let height = row.map { $0.sizeThatFits(ProposedViewSize(width: w, height: nil)).height }.max() ?? 0
            out += (0..<columns).map { CGRect(x: CGFloat($0) * (w + spacing), y: y, width: w, height: height) }
            y += height + spacing
        }
        cache[width] = out
        return out
    }
}
