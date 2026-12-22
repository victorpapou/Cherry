import AppKit
import SwiftUI

/// The settings window's page tabs, on the space tabs' machinery (owner
/// 2026-12-17): a fixed list of pages — nothing is carried or added, only
/// the glass pill rides. Hover fills and the edge melts are the row's own;
/// the names need no melt masks, for no tab is ever dragged over them.
final class SettingsTabs: NSView, TabStrip {
    static let gap: CGFloat = 4
    static let height: CGFloat = Metrics.tab.height

    var onSelect: ((SettingsModel.Page) -> Void)?
    var onPlaced: ((NSRect?) -> Void)?

    /// The glass lies under the strip: the names stand over it in true ink.
    private let plate = TabPlate()
    private let strip = StripView()
    private var tabs: [(
        page: SettingsModel.Page, button: TabButton, face: NSView,
        icon: NSHostingView<PageIcon>, label: NSTextField
    )] = []
    private var current = SettingsModel.Page.general
    private var hovered: Int?
    /// Goes up on every pick; the page's plate answers with a bounce.
    private var picks: [SettingsModel.Page: Int] = [:]
    /// Goes up on every ride: the face returns home only on the latest one.
    private var landing = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(plate)
        plate.wantsLayer = true
        strip.wantsLayer = true
        strip.glass = plate
        addSubview(strip)
        // The pill takes the tab's own corners, not a capsule's.
        plate.pillRadius = Metrics.tabRadius
        for page in SettingsModel.Page.allCases { make(page) }
        // A press on the glass is a press on the open tab: its face goes
        // inside for as long as the press lasts, and its plate answers with
        // a bounce (the spaces' own road, owner 2026-12-17).
        plate.onPress = { [weak self] _ in self?.glassPressed() }
        plate.onRelease = { [weak self] _ in self?.glassReleased() }
    }

    /// The open tab is pressed: its face goes inside the glass, true ink
    /// over it, and answers with a bounce.
    private func glassPressed() {
        setFaceInGlass(true)
        again()
    }

    /// The press is over: the face comes home once the glass has settled.
    private func glassReleased() {
        landing += 1
        let this = landing
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.Time.normal) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, this == self.landing else { return }
                self.setFaceInGlass(false)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: fullWidth, height: Self.height)
    }

    var fullWidth: CGFloat {
        CGFloat(tabs.count) * Metrics.tab.width + CGFloat(max(0, tabs.count - 1)) * Self.gap
    }    // The scroller rides any strip; the settings' row has no tail.
    var rowHeight: CGFloat { Self.height }
    var addNaturalX: CGFloat { fullWidth }
    var tailButtonWidth: CGFloat { 0 }
    func stickAdd(at limit: CGFloat?) {}

    /// DESIGN-TODO: the ground behind the settings' strip is the window's
    /// own frosted glass — no flat colour to paint back over the melt, so
    /// the pill is not compensated where the row melts. The list is fixed
    /// (three pages); the row never overflows today.
    func meltGlass(_ mask: CAGradientLayer?) {}

    var stripLayer: CALayer? { strip.layer }

    /// Where the open page's tab stands.
    var openFrame: NSRect {
        var x: CGFloat = 0
        for tab in tabs {
            if tab.page == current {
                return NSRect(x: x, y: 0, width: Metrics.tab.width, height: Self.height)
            }
            x += Metrics.tab.width + Self.gap
        }
        return .zero
    }

    /// The glass pill's frame, for the tests.
    var pillFrame: NSRect { plate.frame }

    private func make(_ page: SettingsModel.Page) {
        let button = TabButton(title: "", target: self, action: #selector(pick(_:)))
        button.isBordered = false
        button.tag = tabs.count
        button.setAccessibilityLabel(page.title)
        // The tab's corners, not a capsule's: the fill melts into them.
        button.fill.radius = Metrics.tabRadius
        // The face carries the icon and the name together: on a ride it goes
        // inside the glass and travels with it, as the spaces' does. Flipped,
        // like the strip: the plate's own top is the tab's top.
        let face = SettingsFace(frame: .zero)
        button.addSubview(face)
        let icon = NSHostingView(rootView: PageIcon(page: page, picked: 0))
        // No safe area: macOS 26 hosting views inset the content, and the
        // plate shifted 6 pt down inside its own 20×20 (owner 2026-12-17).
        icon.safeAreaRegions = []
        face.addSubview(icon)
        let label = NSTextField(labelWithString: page.title)
        label.alignment = .center
        face.addSubview(label)
        style(label, chosen: page == current)
        button.isCurrent = page == current
        strip.addSubview(button)
        tabs.append((page, button, face, icon, label))
    }

    /// Another page is open: the glass rides to it over the strip, the
    /// faces standing in their buttons (the spaces' own road: the glass
    /// carries nothing on a plain pick, owner 2026-12-17).
    func select(_ page: SettingsModel.Page, animated: Bool = true) {
        guard page != current else { return }
        current = page
        for tab in tabs {
            let chosen = tab.page == current
            tab.button.isCurrent = chosen
            style(tab.label, chosen: chosen)
        }
        paint()
        setFaceInGlass(false)
        place(animated: animated)
    }

    /// While the glass is pressed, the open page's face lives inside it; at
    /// rest it stands in its button, in true ink (the spaces' own road,
    /// owner 2026-12-17).
    private func setFaceInGlass(_ inside: Bool) {
        guard let open = tabs.firstIndex(where: { $0.page == current }) else { return }
        let want = inside ? tabs[open].face : nil
        guard plate.hosted !== want else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let previous = plate.hosted, let old = tabs.first(where: { $0.face === previous }) {
            previous.removeFromSuperview()
            old.button.addSubview(previous)
            previous.frame = old.button.bounds
        }
        if inside {
            plate.host(want, at: open)
            plate.held = open
        } else {
            plate.host(nil, at: open)
            plate.held = nil
        }
        CATransaction.commit()
    }

    /// The open tab was clicked again: only its plate bounces.
    private func again() {
        guard let at = tabs.firstIndex(where: { $0.page == current }) else { return }
        bounce(at)
    }

    @objc private func pick(_ sender: NSButton) {
        guard tabs.indices.contains(sender.tag) else { return }
        let page = tabs[sender.tag].page
        bounce(sender.tag)
        // The pill rides before SwiftUI's update catches up; the page
        // binding only tells the pages (owner 2026-12-17).
        select(page)
        onSelect?(page)
    }

    private func bounce(_ at: Int) {
        let tab = tabs[at]
        picks[tab.page, default: 0] += 1
        tab.icon.rootView = PageIcon(page: tab.page, picked: picks[tab.page] ?? 0)
    }

    private func style(_ label: NSTextField, chosen: Bool) {
        label.font = .systemFont(ofSize: 13, weight: chosen ? .semibold : .medium)
        label.textColor = chosen ? .labelColor : .secondaryLabelColor
    }

    override func layout() {
        super.layout()
        strip.frame = bounds
        place(animated: false)
    }

    /// The plate lands 7.5 pt from the tab's top, the name's glyphs at 35 —
    /// the old row's own places (padding 3, spacing 4, centred in 52).
    static let iconTop: CGFloat = 7.5
    /// The name's line box top; its glyphs land at 35, as before.
    static let labelTop: CGFloat = 31.5

    private func place(animated: Bool) {
        var x: CGFloat = 0
        var spots: [NSRect] = []
        for tab in tabs {
            let frame = NSRect(x: x, y: 0, width: Metrics.tab.width, height: Self.height)
            spots.append(frame)
            tab.button.frame = frame
            // The face fills its button while it stands there; inside the
            // glass the plate pins it itself.
            if tab.face.superview === tab.button { tab.face.frame = tab.button.bounds }
            // The plate at 7.5 pt, the name's line box at 31.5: the same
            // places the old SwiftUI row put them.
            tab.icon.frame = NSRect(
                x: (frame.width - Metrics.iconSide) / 2, y: Self.iconTop,
                width: Metrics.iconSide, height: Metrics.iconSide
            )
            tab.icon.clipsToBounds = false
            tab.label.frame = NSRect(
                x: (frame.width - tab.label.fittingSize.width) / 2, y: Self.labelTop,
                width: tab.label.fittingSize.width, height: tab.label.fittingSize.height
            )
            x += frame.width + Self.gap
        }
        plate.place(spots)
        guard let open = tabs.firstIndex(where: { $0.page == current }) else { return }
        let frame = spots[open]
        onPlaced?(animated ? frame : nil)
        if animated, window != nil {
            Glide.span(plate, x: frame.minX, width: frame.width, spring: Motion.fast.eased)
        } else if !Glide.isMoving(plate) {
            plate.frame = frame
        }
    }

    // MARK: - Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) { hover(event) }

    override func mouseMoved(with event: NSEvent) { hover(event) }

    override func mouseExited(with event: NSEvent) { setHovered(nil) }

    private func hover(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        setHovered(tabs.firstIndex { $0.button.frame.contains(point) })
    }

    func setHovered(_ index: Int?) {
        guard index != hovered else { return }
        hovered = index
        paint()
    }

    private func paint() {
        for (place, tab) in tabs.enumerated() {
            tab.button.showsFill = place == hovered && tab.page != current
        }
    }
}

/// A tab's icon and name, as one view the glass can carry. Flipped: y grows
/// down, as in the strip and in the button.
final class SettingsFace: NSView {
    override var isFlipped: Bool { true }
}

/// Lays the strip out: centered while the row fits its room, the whole room
/// once the row outgrows it. The room is the window's own width; the melt
/// takes the edges only past that (owner 2026-12-17).
final class StripHost: NSView {
    let scroller: TabScroller

    init(_ strip: SettingsTabs) {
        scroller = TabScroller(strip, pinned: false)
        super.init(frame: .zero)
        addSubview(scroller)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let content = scroller.tabs.intrinsicContentSize.width + 2 * TabScroller.spill
        let width = min(content, bounds.width)
        scroller.frame = NSRect(
            x: (bounds.width - width) / 2, y: 0, width: width, height: bounds.height
        )
        scroller.room = width - 2 * TabScroller.spill
    }
}

/// The settings' tab row in SwiftUI's body: the scroller hosted whole, the
/// page only told along — the pill rides by its own spring, however SwiftUI
/// rebuilds the pages (owner 2026-12-17).
struct PageTabs: NSViewRepresentable {
    @Binding var page: SettingsModel.Page

    @MainActor
    final class Coordinator {
        var page: Binding<SettingsModel.Page>?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> StripHost {
        let strip = SettingsTabs()
        context.coordinator.page = $page
        strip.onSelect = { [weak coordinator = context.coordinator] picked in
            coordinator?.page?.wrappedValue = picked
        }
        strip.select(page, animated: false)
        return StripHost(strip)
    }

    func updateNSView(_ host: StripHost, context: Context) {
        context.coordinator.page = $page
        (host.scroller.tabs as? SettingsTabs)?.select(page)
    }
}
