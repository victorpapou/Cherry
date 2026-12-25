import AppKit
import CherryUI

/// The rim and shadows of the drag card, standing under the task whose note
/// is open in the sidebar (owner 2026-12-19). No fill: the selection and ⌥
/// plates show through it.
// CUSTOM-VIEW: an outline with shadows under one paragraph of a text view.
final class OpenTaskCard: NSView {
    var taskId = ""
    private let shade = CALayer()
    private let hole = CAShapeLayer()
    private let rim = CALayer()

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        hole.fillRule = .evenOdd
        shade.mask = hole
        for (y, blur) in [(CGFloat(4), CGFloat(16)), (2, 8), (0, 4)] {
            let shadow = CALayer()
            shadow.shadowColor = NSColor.black.cgColor
            shadow.shadowOpacity = 0.025
            shadow.shadowRadius = blur / 2
            // The view is flipped: a positive offset falls downwards.
            shadow.shadowOffset = CGSize(width: 0, height: y)
            shade.addSublayer(shadow)
        }
        rim.cornerRadius = Layout.cardRadius
        rim.cornerCurve = .continuous
        rim.borderWidth = 1
        layer?.addSublayer(shade)
        layer?.addSublayer(rim)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        let shape = TaskImages.continuous(bounds, Layout.cardRadius).cgPath
        let outside = CGMutablePath()
        // Room for the widest shadow; the inside stays clean.
        outside.addRect(bounds.insetBy(dx: -24, dy: -24))
        outside.addPath(shape)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hole.path = outside
        rim.frame = bounds
        rim.borderColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        shade.sublayers?.forEach { $0.shadowPath = shape }
        CATransaction.commit()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsDisplay = true
    }
}

extension ColumnTextView {
    /// The task whose note the open sidebar shows; `nil` when it is shut.
    static var openTaskId: String? {
        didSet {
            guard openTaskId != oldValue else { return }
            NotificationCenter.default.post(name: openTaskChanged, object: nil)
        }
    }
    static let openTaskChanged = Notification.Name("cherry.openTaskChanged")

    /// `animated` only when another note was opened; a task that moved or a
    /// column laid out anew takes its card along at once.
    func syncOpenCard(animated: Bool) {
        guard !isPage else { return }
        syncTreeStates()
        let index = Self.openTaskId.flatMap { id in rows.firstIndex { $0.taskId == id } }
        let area = index.flatMap { rows[$0].id == liftedRow ? nil : rowArea($0) }
        if let card = openCard, area == nil || card.taskId != Self.openTaskId {
            openCard = nil
            if animated {
                Glide.alpha(card, to: 0) { card.removeFromSuperview() }
            } else {
                card.removeFromSuperview()
            }
        }
        guard let area, let id = Self.openTaskId else { return }
        if let card = openCard {
            if card.frame != area { card.frame = area }
            return
        }
        let card = OpenTaskCard(frame: area)
        card.taskId = id
        card.alphaValue = animated ? 0 : 1
        addSubview(card, positioned: .below, relativeTo: nil)
        openCard = card
        if animated { Glide.alpha(card, to: 1) }
    }

    @objc func openTaskMoved() { syncOpenCard(animated: true) }
}
