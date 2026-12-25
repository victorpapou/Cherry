import AppKit
import SwiftUI

/// The system's tabs with the glass lens that lifts under a press and drag.
/// Only the segmented control an `NSTabView` drives has it on macOS 26 (as in
/// Ambry), so the strip is taken out of a tab view.
struct LensTabs: NSViewRepresentable {
    let labels: [String]
    let selected: Int
    let width: CGFloat
    let select: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let tabs = NSTabView()
        for label in labels {
            let item = NSTabViewItem(identifier: label)
            item.label = label
            tabs.addTabViewItem(item)
        }
        tabs.setFrameSize(NSSize(width: width + 40, height: tabs.minimumSize.height))
        tabs.layoutSubtreeIfNeeded()
        context.coordinator.tabs = tabs
        let holder = NSView()
        // The strip alone goes on screen: the tab view, which keeps driving
        // it, would draw the edges of its empty page round it.
        if let strip = tabs.subviews.lazy.compactMap({ $0 as? NSSegmentedControl }).first {
            context.coordinator.strip = strip
            for index in 0..<strip.segmentCount {
                strip.setWidth((width - 8) / CGFloat(strip.segmentCount), forSegment: index)
            }
            if #available(macOS 26.0, *) { strip.borderShape = .capsule }
            strip.sizeToFit()
            strip.setFrameOrigin(.zero)
            strip.autoresizingMask = []
            holder.addSubview(strip)
        }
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
        context.coordinator.strip?.selectedSegment = selected
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        context.coordinator.strip?.frame.size
    }

    @MainActor
    final class Coordinator: NSObject, NSTabViewDelegate {
        var tabs: NSTabView?
        var strip: NSSegmentedControl?
        var select: ((Int) -> Void)?

        func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
            guard let item else { return }
            let index = tabView.indexOfTabViewItem(item)
            // After the control is done with the click.
            DispatchQueue.main.async { [weak self] in self?.select?(index) }
        }
    }
}
