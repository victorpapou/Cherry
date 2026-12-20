import AppKit
import YattUI

/// Two fingers across the page walk between notes, as they walk between
/// spaces on the board (owner 2026-12-20): a pull brings up the sign, past
/// the mark it turns, short of it the page springs back. Right is back to
/// the parent, left is forward to the subtask left.
@MainActor
final class PaneSwipe {
    /// The pane is narrower than the board, so the pull is shorter.
    private static let pull: CGFloat = 200

    private weak var pane: DetailPaneView?
    private weak var page: NSView?
    private var over: CGFloat = 0
    /// Decided by the gesture's first few points: sideways, or the scroll's.
    private var sideways: Bool?
    private var travel = CGSize.zero
    private var armed = false
    private var sign = SwipeSign()
    /// The glide after a pull is spent here.
    private var spent = false

    init(pane: DetailPaneView, page: NSView) {
        self.pane = pane
        self.page = page
    }

    /// True if the event is the swipe's own.
    func take(_ event: NSEvent) -> Bool {
        if !event.momentumPhase.isEmpty { return spent }
        if event.phase.contains(.began) {
            over = 0
            armed = false
            spent = false
            travel = .zero
            sideways = starts(event) ? nil : false
            return false
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            guard over != 0 else { return false }
            letGo(cancelled: event.phase.contains(.cancelled))
            return true
        }
        guard event.phase.contains(.changed), event.hasPreciseScrollingDeltas else { return false }
        let dx = event.scrollingDeltaX
        if sideways == nil {
            // The first grain points anywhere: judged by a few points of way.
            travel.width += abs(dx)
            travel.height += abs(event.scrollingDeltaY)
            guard travel.width + travel.height >= 6 else { return true }
            sideways = travel.width > travel.height * 1.5
        }
        guard sideways == true else { return false }
        spent = true
        let next = over + dx
        over = over != 0 && next * over <= 0 ? 0 : next
        show()
        return true
    }

    /// The fingers came down on the page, and not on something in it that
    /// scrolls sideways itself.
    private func starts(_ event: NSEvent) -> Bool {
        guard let pane, event.window === pane.window, !pane.isHiddenOrHasHiddenAncestor,
              pane.bounds.width > 1, pane.bounds.contains(pane.convert(event.locationInWindow, from: nil))
        else { return false }
        var view = pane.window?.contentView?.superview?.hitTest(event.locationInWindow)
        while let current = view {
            if let scroll = current as? NSScrollView, let document = scroll.documentView,
               document.frame.width > scroll.contentView.bounds.width + 1 {
                return false
            }
            view = current.superview
        }
        return true
    }

    private func show() {
        guard let pane, over != 0, pane.canTurn(forward: over < 0) else {
            shift(over * 0.1)
            armed = false
            sign.removeFromSuperview()
            return
        }
        let part = min(abs(over) / Self.pull, 1)
        shift(over * 0.3)
        if sign.superview == nil { pane.addSubview(sign, positioned: .above, relativeTo: nil) }
        let size = SwipeSign.size, inset: CGFloat = 16
        sign.stand(at: NSPoint(
            x: over > 0 ? inset : pane.bounds.width - inset - size, y: pane.bounds.midY - size / 2))
        sign.show(
            SwipeTarget(icon: over > 0 ? "chevron.left" : "chevron.right", color: .systemGray),
            part: part, appear: min(part / 0.3, 1))
        if (part >= 1) != armed {
            armed = part >= 1
            NSHapticFeedbackManager.defaultPerformer.perform(
                armed ? .levelChange : .alignment, performanceTime: .now)
            if armed { sign.pop() }
        }
    }

    private func letGo(cancelled: Bool) {
        let forward = over < 0, go = armed && !cancelled
        over = 0
        armed = false
        shift(0, sprung: !go)
        if sign.superview != nil {
            let leaving = sign
            sign = SwipeSign()
            leaving.leave()
        }
        if go { pane?.turn(forward: forward) }
    }

    private func shift(_ x: CGFloat, sprung: Bool = false) {
        page?.wantsLayer = true
        guard let layer = page?.layer else { return }
        let from = layer.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "back")
        layer.transform = CATransform3DMakeTranslation(x, 0, 0)
        CATransaction.commit()
        guard sprung else { return }
        let law = Motion.normal.eased
        let back = CASpringAnimation(keyPath: "transform.translation.x")
        back.fromValue = from
        back.toValue = 0
        back.mass = law.mass
        back.stiffness = law.stiffness
        back.damping = law.damping
        back.duration = back.settlingDuration
        layer.add(back, forKey: "back")
    }
}

/// The pane's scroll, which hands sideways fingers to the swipe. Its own
/// `scrollWheel` also turns responsive scrolling off: that takes events
/// straight from the queue, and the swipe worked every other time.
final class PaneScrollView: NSScrollView {
    var swipe: PaneSwipe?

    override func scrollWheel(with event: NSEvent) {
        if swipe?.take(event) != true { super.scrollWheel(with: event) }
    }
}
