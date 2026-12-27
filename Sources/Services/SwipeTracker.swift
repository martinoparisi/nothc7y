import Foundation

/// Turns the scroll events of a two-finger swipe on the trackpad into "next" or "previous", once per swipe.
/// Distances follow the fingers: positive to the right and down, whatever the scroll direction set in macOS.
nonisolated struct SwipeTracker {
    enum Direction { case left, right }
    enum Phase { case began, changed, ended }

    /// How far the fingers travel, in points, before the swipe counts.
    static let threshold = 40.0

    private var x = 0.0
    private var y = 0.0
    private var armed = false

    mutating func feed(dx: Double, dy: Double, phase: Phase) -> Direction? {
        if phase == .began { x = 0; y = 0; armed = true }
        guard armed else { return nil }
        if phase == .ended { armed = false; return nil }
        x += dx
        y += dy
        // Mostly sideways: a slanted scroll must not skip the song.
        guard abs(x) >= Self.threshold, abs(x) > abs(y) * 2 else { return nil }
        armed = false
        return x < 0 ? .left : .right
    }
}
