import AppKit
import SwiftUI

/// The system's tabs with the glass lens that lifts under a press and drag.
/// Only the segmented control an `NSTabView` drives has it on macOS 26 (as in
/// Ambry), so a tab view is cut down to its strip.
struct LensTabs: NSViewRepresentable {
    let labels: [String]
    let selected: Int
    let width: CGFloat
    let select: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let tabs = NSTabView()
        tabs.tabViewBorderType = .none
        tabs.drawsBackground = false
        for label in labels {
            let item = NSTabViewItem(identifier: label)
            item.label = label
            tabs.addTabViewItem(item)
        }
        // Barely wider than the strip: the empty page under it would otherwise
        // peek out at the sides.
        tabs.setFrameSize(NSSize(width: width + 22, height: tabs.minimumSize.height))
        tabs.layoutSubtreeIfNeeded()
        context.coordinator.tabs = tabs
        let holder = Holder()
        holder.addSubview(tabs)
        fit(tabs)
        holder.pin()
        tabs.delegate = context.coordinator
        return holder
    }

    func updateNSView(_ holder: NSView, context: Context) {
        context.coordinator.select = select
        guard let tabs = context.coordinator.tabs,
            let current = tabs.selectedTabViewItem, tabs.indexOfTabViewItem(current) != selected
        else { return }
        // A change from outside is not the user's choice.
        tabs.delegate = nil
        tabs.selectTabViewItem(at: selected)
        tabs.delegate = context.coordinator
        // The tab view rebuilds its strip on a selection.
        fit(tabs)
        (holder as? Holder)?.pin()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        context.coordinator.tabs.flatMap { Self.strip($0)?.frame.size }
    }

    static func strip(_ tabs: NSTabView) -> NSSegmentedControl? {
        tabs.subviews.lazy.compactMap { $0 as? NSSegmentedControl }.first
    }

    /// Widens the segments and moves the tab view's margins out of the holder.
    private func fit(_ tabs: NSTabView) {
        guard let strip = Self.strip(tabs) else { return }
        for index in 0..<strip.segmentCount {
            strip.setWidth((width - 8) / CGFloat(strip.segmentCount), forSegment: index)
        }
        if #available(macOS 26.0, *) { strip.borderShape = .capsule }
        strip.sizeToFit()
        tabs.needsLayout = true
        tabs.layoutSubtreeIfNeeded()
    }

    /// Keeps the strip at the holder's corner: the tab view centres it again
    /// with every layout of its own.
    private final class Holder: NSView {
        override func layout() {
            super.layout()
            pin()
        }

        func pin() {
            guard let tabs = subviews.first as? NSTabView, let strip = LensTabs.strip(tabs) else { return }
            tabs.layoutSubtreeIfNeeded()
            // Its edges cross the capsule's ends.
            for view in tabs.subviews where view !== strip { view.alphaValue = 0 }
            let at = strip.convert(strip.bounds, to: self).origin
            tabs.setFrameOrigin(NSPoint(x: tabs.frame.minX - at.x, y: tabs.frame.minY - at.y))
        }
    }

    final class Coordinator: NSObject, NSTabViewDelegate {
        var tabs: NSTabView?
        var select: ((Int) -> Void)?

        func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
            guard let item else { return }
            let index = tabView.indexOfTabViewItem(item)
            // After the control is done with the click.
            DispatchQueue.main.async { [weak self] in self?.select?(index) }
        }
    }
}
