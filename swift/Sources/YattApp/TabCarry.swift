import Foundation

/// How a tab is carried, the same along the header's row and down the
/// sidebar's list (owner 2026-12-22): everything here is one-dimensional.
enum TabCarry {
    /// A press that moved less than this is still a click.
    static let slop: CGFloat = 4
    /// The landing is told to be over after this long.
    static let landing: TimeInterval = 0.7
    /// Making way under a held tab, and coming to rest.
    static var making: Spring { Motion.faster.bouncy1 }
    static var resting: Spring { Motion.normal.eased }

    /// Where the carried one stands: kept inside the row, on half points —
    /// between pixels the sign and its ground rounded each its own way.
    static func position(home: CGFloat, travel: CGFloat, total: CGFloat, length: CGFloat) -> CGFloat {
        (min(max(home + travel, 0), total - length) * 2).rounded() / 2
    }

    /// The place it would drop into: past the middles of those before it.
    static func place(at position: CGFloat, length: CGFloat, others: [CGFloat], gap: CGFloat) -> Int {
        var edge: CGFloat = 0
        var place = 0
        for other in others {
            if position + length / 2 > edge + length / 2 + other / 2 { place += 1 }
            edge += other + gap
        }
        return place
    }

    /// Which stands where once `from` has gone to `to`.
    static func order(_ count: Int, from: Int, to: Int) -> [Int] {
        var order = Array(0..<count)
        order.remove(at: from)
        order.insert(from, at: to)
        return order
    }
}
