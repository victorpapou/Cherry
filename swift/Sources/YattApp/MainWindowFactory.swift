import AppKit
import YattUI

/// Builds the native window shell: an `NSSplitViewController` with the main
/// content and a system inspector.
///
/// Phase 1.5 structure (owner decision):
/// - item 1 — main content: header and board columns. Its view is an
///   `NSBackgroundExtensionView` whose content fills the item, so the board
///   background runs under the titlebar and under the inspector's glass.
/// - item 2 — task pane: `NSSplitViewItem(inspectorWithViewController:)`.
///   Glass, safe area, corner clipping and the collapse animation are
///   AppKit's (macOS 26); the pane's own material is AppKit's too — the
///   inspector view controller keeps its root transparent (see
///   `InspectorViewController`).
///
/// The content item opts into `automaticallyAdjustsSafeAreaInsets`, which is
/// what tells AppKit the inspector may float over it; the board then stops its
/// interactive columns at the safe-area trailing edge while its background
/// continues underneath.
@MainActor
final class MainWindowFactory {
    /// `NSSplitView` autosave name. The overlay inspector takes its initial
    /// width from this autosave entry, so the entry is seeded each launch.
    static let splitAutosaveName = "yatt.main.split"
    /// Collapsed state is mirrored separately so the pane comes back exactly
    /// as the user left it (the autosave frames also carry it).
    static let collapsedKey = "yatt.main.inspectorCollapsed"
    /// Pane width in points, saved on every split resize.
    static let widthKey = "yatt.main.inspectorWidth"

    @MainActor
    final class Scene {
        let window: NSWindow
        let split: NSSplitViewController
        let mainItem: NSSplitViewItem
        let inspectorItem: NSSplitViewItem
        let board: BoardView
        let pane: InspectorViewController

        private var resizeObserver: NSObjectProtocol?
        private var collapsedObservation: NSKeyValueObservation?
        /// Retains the toolbar's delegate (the window holds it weakly) and
        /// the observation that hides the pane's section when it collapses.
        fileprivate var toolbarDelegate: BoardToolbarDelegate?
        fileprivate var toolbarObservation: NSKeyValueObservation?

        /// The scene's own callback (the AppDelegate wires it to the
        /// update check).
        var onCheckUpdates: (() -> Void)?

        init(
            window: NSWindow,
            split: NSSplitViewController,
            mainItem: NSSplitViewItem,
            inspectorItem: NSSplitViewItem,
            board: BoardView,
            pane: InspectorViewController
        ) {
            self.window = window
            self.split = split
            self.mainItem = mainItem
            self.inspectorItem = inspectorItem
            self.board = board
            self.pane = pane
        }

        /// Show the window and start persisting the pane geometry.
        func show() {
            window.makeKeyAndOrderFront(nil)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.observeState()
                }
            }
        }

        /// Write the pane state immediately (called on quit so a drag that is
        /// not followed by another split event is still saved).
        func persistPaneState() {
            let defaults = UserDefaults.standard
            defaults.set(
                inspectorItem.isCollapsed,
                forKey: MainWindowFactory.collapsedKey
            )
            if !inspectorItem.isCollapsed {
                let width = inspectorItem.viewController.view.frame.width
                if width > 0 {
                    defaults.set(Double(width), forKey: MainWindowFactory.widthKey)
                }
            }
        }

        /// Open the pane if it is collapsed.
        func showInspector() {
            guard inspectorItem.isCollapsed else { return }
            split.toggleInspector(nil)
        }

        func toggleInspector() {
            split.toggleInspector(nil)
        }

        /// The help sheet (owner request 2026-12-12): a native sheet —
        /// presented on the window through `NSWindow.beginSheet`, the file
        /// dialogs' API. One sheet at a time.
        func showHelp() {
            guard window.sheets.isEmpty else { return }
            HelpSheetController().present(over: window)
        }

        // MARK: - Persistence

        /// Pane geometry is restored by seeding the split view's autosave
        /// frames at construction (`seedSplitAutosave`); live drags are saved
        /// from the split view's resize notification and the collapsed state
        /// from KVO.
        private func observeState() {
            // The pane's section of the toolbar follows the pane from the
            // first moment (the window is on screen by now, the toolbar
            // exists, the section takes effect).
            if let toolbar = window.toolbar {
                toolbarDelegate?.setPaneSection(!inspectorItem.isCollapsed, in: toolbar)
            }
            if collapsedObservation == nil {
                collapsedObservation = inspectorItem.observe(
                    \.isCollapsed,
                    options: [.new]
                ) { [weak self] _, _ in
                    MainActor.assumeIsolated {
                        self?.persistPaneState()
                    }
                }
            }
            if resizeObserver == nil {
                resizeObserver = NotificationCenter.default.addObserver(
                    forName: NSSplitView.didResizeSubviewsNotification,
                    object: split.splitView,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.persistPaneState()
                    }
                }
            }
        }
    }

    // MARK: - Autosave seeding

    /// AppKit's overlay inspector takes its initial width from the split
    /// view's autosave frames, not from `preferredThicknessFraction` (that is
    /// only consulted on fullscreen and divider double-clicks) and not from
    /// `minimumThickness` (that would pin the minimum). Seeding the frames
    /// with the width saved last run makes the restore exact while the item's
    /// real minimum stays 320 pt. AppKit keeps the entry up to date after
    /// that; the app only refreshes it on the next launch.
    private static func seedSplitAutosave(width: CGFloat, collapsed: Bool) {
        let total = Layout.windowWidth
        let height = Layout.windowHeight
        let mainWidth = max(total - width, 0)
        let frames: [String]
        if collapsed {
            frames = [
                String(format: "0.000000, 0.000000, %.6f, %.6f, NO, NO", total, height),
                String(format: "%.6f, 0.000000, %.6f, %.6f, YES, NO", total, width, height),
            ]
        } else {
            frames = [
                String(format: "0.000000, 0.000000, %.6f, %.6f, NO, NO", mainWidth, height),
                String(format: "%.6f, 0.000000, %.6f, %.6f, NO, NO", mainWidth, width, height),
            ]
        }
        UserDefaults.standard.set(
            frames,
            forKey: "NSSplitView Subview Frames \(splitAutosaveName)"
        )
    }

    static func make(
        store: BoardStore,
        paneWidth requestedWidth: CGFloat? = nil,
        collapsed requestedCollapsed: Bool? = nil,
        autosave: Bool = true
    ) -> Scene {
        // Pane geometry saved last run. A fresh install starts at the design
        // width (400). `--snapshot` overrides both values for a stable image.
        let savedWidth = UserDefaults.standard.double(forKey: widthKey)
        let restoredWidth = requestedWidth
            ?? (savedWidth > 0 ? CGFloat(savedWidth) : Layout.paneWidth)
        let paneWidth = min(
            max(restoredWidth, Layout.paneMinWidth),
            Layout.paneMaxWidth
        )
        let paneCollapsed = requestedCollapsed
            ?? (UserDefaults.standard.object(forKey: collapsedKey) as? Bool == true)
        if autosave {
            seedSplitAutosave(width: paneWidth, collapsed: paneCollapsed)
        }

        let window = NSWindow(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: Layout.windowWidth,
                height: Layout.windowHeight
            ),
            styleMask: [
                .titled, .closable, .miniaturizable, .resizable, .fullSizeContentView,
            ],
            backing: .buffered,
            defer: false
        )
        window.title = "Yatt"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: Layout.windowMinWidth, height: Layout.windowMinHeight)
        window.isOpaque = true
        window.backgroundColor = Palette.windowBG

        let split = NSSplitViewController()
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        split.splitView.autosaveName = autosave ? splitAutosaveName : nil

        // ---- Item 1: header + columns -----------------------------------
        let board = BoardView(store: store)
        let mainVC = NSViewController()
        if #available(macOS 26.0, *) {
            let extensionView = NSBackgroundExtensionView()
            // The board fills the whole item so its own background runs under
            // the titlebar and under the overlaid inspector; only its content
            // (header, columns) respects the safe area.
            extensionView.automaticallyPlacesContentView = false
            extensionView.contentView = board
            board.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                board.leadingAnchor.constraint(equalTo: extensionView.leadingAnchor),
                board.trailingAnchor.constraint(equalTo: extensionView.trailingAnchor),
                board.topAnchor.constraint(equalTo: extensionView.topAnchor),
                board.bottomAnchor.constraint(equalTo: extensionView.bottomAnchor),
            ])
            mainVC.view = extensionView
        } else {
            mainVC.view = board
        }
        let mainItem = NSSplitViewItem(viewController: mainVC)
        mainItem.canCollapse = false
        // The columns scroll sideways when the board is narrower than them,
        // but under 380 the bar throws search and «?» out and cuts the
        // space's name: the pane gives way first.
        mainItem.minimumThickness = 380
        mainItem.holdingPriority = .defaultLow
        mainItem.titlebarSeparatorStyle = .none
        if #available(macOS 26.0, *) {
            // Lets the inspector float over this item and adjusts the safe
            // area so the columns stop at the pane.
            mainItem.automaticallyAdjustsSafeAreaInsets = true
        }

        // ---- Item 2: the task inspector ---------------------------------
        let pane = InspectorViewController()
        let inspectorItem = NSSplitViewItem(inspectorWithViewController: pane)
        // Without autosave (snapshot mode) the item's minimum is the only
        // width lever, so pin it to the requested width for that render.
        inspectorItem.minimumThickness = autosave ? Layout.paneMinWidth : paneWidth
        inspectorItem.maximumThickness = Layout.paneMaxWidth
        // Also restore the saved width for fullscreen entry and divider
        // double-clicks; the launch width itself comes from the seeded
        // autosave frames (`seedSplitAutosave`).
        inspectorItem.preferredThicknessFraction = paneWidth / Layout.windowWidth
        inspectorItem.canCollapse = true
        inspectorItem.canCollapseFromWindowResize = false
        inspectorItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        // Just above the board's (250): the window resize still goes to the
        // board, but the divider stays draggable. `.defaultHigh` pinned the
        // pane at its width and the drag did nothing (PaneResizeTests).
        inspectorItem.holdingPriority = NSLayoutConstraint.Priority(251)
        inspectorItem.titlebarSeparatorStyle = .none
        // Restore the collapsed state before the item joins the split view:
        // a collapsed item does not load its view until it is expanded.
        if paneCollapsed {
            inspectorItem.isCollapsed = true
        }

        split.addSplitViewItem(mainItem)
        split.addSplitViewItem(inspectorItem)
        // The page melts under the bar as in a note window. The system's
        // scroll edge stood over the page as a flat plate that cut the big
        // checkbox (owner 2026-12-14).

        // ---- The native toolbar (owner decision 2026-12-12: «да, nstoolbar»)
        // The system's unified bar carries the search glass at the trailing
        // edge of the main area and the pane's toggle/close in its own
        // section after the system's inspector tracking separator. The bar,
        // its height and the traffic-light insets are the system's — the
        // lights sit in the bar, not pressed to the board's corner. The
        // header (title, play, 🍅) stays in the board, below the bar, as in
        // the mock («он в макете идет ПОСЛЕ тулбара»).
        // No glass of its own: a bare sign, as the «+» beside the spaces
        // (owner 2026-12-14).
        let paneToggle = BareButton(symbol: "interface.window.on.rectangle.dashed")
        let paneClose = GlassButton(
            frame: .zero,
            glyphs: [
                .init(
                    content: .symbol(SymbolName.xmark),
                    size: Typography.toolbarCloseIconSize,
                    color: Palette.headerGlyph,
                    frame: CGRect(x: 11.5, y: 11.5, width: 13, height: 13)
                ),
            ],
            style: .glass
        )
        let help = GlassButton(
            frame: .zero,
            glyphs: [
                .init(
                    content: .symbol("questionmark"),
                    size: Typography.toolbarPaneIconSize,
                    color: Palette.headerGlyph,
                    frame: CGRect(x: 11.5, y: 11.5, width: 13, height: 13)
                ),
            ],
            style: .glass
        )
        help.setAccessibilityElement(true)
        help.setAccessibilityRole(.button)
        help.setAccessibilityLabel("Справка")
        help.toolTip = "Справка"
        help.setAction { [weak board] in board?.onHelp?() }
        // The update badge: the traffic lights' own material — a painted
        // gradient sphere, not glass — with a black up arrow on it (owner
        // 2026-12-14). It stands right of the green light with the same gap
        // as between the lights themselves; under the mouse a soft gray
        // plate of a tab's height fades in behind the dot.
        let updateBadge = UpdateBadgeHost()
        updateBadge.setAccessibilityElement(true)
        updateBadge.setAccessibilityRole(.button)
        updateBadge.setAccessibilityLabel("Проверить обновления")
        updateBadge.toolTip = "Проверить обновления"
        paneToggle.setAccessibilityLabel("Открыть в отдельном окне")
        paneToggle.toolTip = "Открыть в отдельном окне"
        paneToggle.press = { [weak board] in board?.onPopOut?() }
        // While the pane is open the close button closes it; when shut, the
        // whole section hides (the menu's ⌘⌥I brings the pane back).
        paneClose.setAction { [weak split] in split?.toggleInspector(nil) }

        let delegate = BoardToolbarDelegate(
            searchHost: board.searchGlass.host,
            help: help,
            paneToggle: paneToggle,
            paneClose: paneClose
        )
        board.searchGlass.grown.to = { [weak board] width in board?.searchWidth = width }
        let toolbar = NSToolbar(identifier: "yatt.toolbar")
        toolbar.delegate = delegate
        toolbar.displayMode = .iconOnly
        // Right clicks in the bar belong to the space tabs.
        toolbar.allowsUserCustomization = false
        if #available(macOS 15.0, *) { toolbar.allowsDisplayModeCustomization = false }
        window.toolbar = toolbar
        // The bar never brings an item back from its «»» menu on its own, only
        // when a width changes under its eyes.
        // The spaces stand beside the traffic lights (owner 2026-12-12), over
        // the bar rather than in it: the bar threw search and help into its
        // «»» menu whenever it misjudged the row of tabs.
        if let lights = window.standardWindowButton(.closeButton), let titlebar = lights.superview {
            // The badge's place is measured, not guessed: right of the green
            // light with the same gap as between the lights themselves, so
            // the dot reads as a fourth light (owner 2026-12-14). The host
            // carries 8 pt of hover room round the dot, so both anchors
            // give it back.
            let zoom = window.standardWindowButton(.zoomButton)
            let minimize = window.standardWindowButton(.miniaturizeButton)
            titlebar.layoutSubtreeIfNeeded()
            let lightGap: CGFloat
            if let zoom, let minimize, zoom.frame.minX > minimize.frame.maxX {
                lightGap = zoom.frame.minX - minimize.frame.maxX
            } else {
                lightGap = 8
            }
            let hoverRoom: CGFloat = 8
            titlebar.addSubview(updateBadge, positioned: .above, relativeTo: nil)
            updateBadge.translatesAutoresizingMaskIntoConstraints = false
            let leading: NSLayoutConstraint
            if let zoom {
                leading = updateBadge.leadingAnchor.constraint(
                    equalTo: zoom.trailingAnchor, constant: lightGap - hoverRoom
                )
            } else {
                leading = updateBadge.leadingAnchor.constraint(
                    equalTo: titlebar.leadingAnchor, constant: 78 + lightGap - hoverRoom
                )
            }
            NSLayoutConstraint.activate([
                leading,
                updateBadge.centerYAnchor.constraint(equalTo: lights.centerYAnchor),
                updateBadge.widthAnchor.constraint(equalToConstant: 30),
                updateBadge.heightAnchor.constraint(equalToConstant: 30),
            ])
            titlebar.addSubview(board.tabScroller, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                board.tabScroller.leadingAnchor.constraint(
                    equalTo: updateBadge.trailingAnchor,
                    constant: lightGap - hoverRoom - TabScroller.spill
                ),
                board.tabScroller.centerYAnchor.constraint(equalTo: lights.centerYAnchor),
            ])
            let pin = board.tabScroller.pin
            titlebar.addSubview(pin, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                pin.leadingAnchor.constraint(equalTo: board.tabScroller.trailingAnchor, constant: -TabScroller.spill),
                pin.centerYAnchor.constraint(equalTo: lights.centerYAnchor),
                pin.widthAnchor.constraint(equalToConstant: 28),
                pin.heightAnchor.constraint(equalToConstant: 28),
            ])
        }
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none

        window.contentViewController = split
        // Assigning the content controller can adopt the controller's fitting
        // size; restore the design size (owner: 1280 × 800).
        window.setContentSize(NSSize(width: Layout.windowWidth, height: Layout.windowHeight))
        window.center()

        let scene = Scene(
            window: window,
            split: split,
            mainItem: mainItem,
            inspectorItem: inspectorItem,
            board: board,
            pane: pane
        )

        scene.toolbarDelegate = delegate
        updateBadge.action = { [weak scene] in scene?.onCheckUpdates?() }
        // The pane's section exists only while the pane is open (v1 «Hidden
        // while it is shut»); the tracking separator the system manages
        // itself. `.initial` covers a launch with a shut pane.
        scene.toolbarObservation = inspectorItem.observe(
            \.isCollapsed,
            options: [.initial, .new]
        ) { [weak scene] _, change in
            let collapsed = change.newValue ?? false
            MainActor.assumeIsolated {
                guard let scene, let toolbar = scene.window.toolbar else { return }
                delegate.setPaneSection(!collapsed, in: toolbar)
            }
        }

        board.onHelp = { [weak scene] in scene?.showHelp() }

        return scene
    }
}

/// The window's toolbar items: a plain view item hosting the board's search
/// glass, and the pane's toggle/close — v1's `PlainToolbarItem` layout
/// (owner decision 2026-12-12: «да, nstoolbar»; the header lives below the
/// bar in the board, as in the mock: «он в макете идет ПОСЛЕ тулбара»).
/// The system's inspector tracking separator between the search and the
/// pane's section is supplied and shown/hidden by the split view controller
/// (the window's content controller), as in Finder.
@MainActor
fileprivate final class BoardToolbarDelegate: NSObject, NSToolbarDelegate {
    private static let searchID = NSToolbarItem.Identifier("yatt.search")
    private static let paneToggleID = NSToolbarItem.Identifier("yatt.paneToggle")
    private static let paneCloseID = NSToolbarItem.Identifier("yatt.paneClose")
    /// The system's inspector tracking separator (its identifier is a stable
    /// string constant; the split view controller manages the item itself).
    private static let inspectorSeparatorID = NSToolbarItem.Identifier(
        rawValue: "NSToolbarInspectorTrackingSeparatorItemIdentifier"
    )

    /// The pane's own section: the separator, a flexible space across the
    /// pane's width, then «в отдельном окне» right beside the close, 8 apart
    /// like any two neighbours (owner 2026-12-14).
    private static let sectionIDs: [NSToolbarItem.Identifier] = [
        inspectorSeparatorID, .flexibleSpace, paneToggleID, paneCloseID,
    ]

    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]

    private static let helpID = NSToolbarItem.Identifier("yatt.help")

    init(searchHost: NSView, help: GlassButton, paneToggle: NSView, paneClose: GlassButton) {
        super.init()

        // Owner rule 2026-12-13 (`Layout.toolbarSpacing`): the same 8 pt
        // between any two neighbouring elements of the bar and from an end
        // button to the window's or pane's edge, on all sides — one token,
        // no per-button corrections. The system's bar itself insets plain
        // items ~4 pt (measured on the @2x screenshot) and adds nothing
        // between two plain items, so every host pads its capsule by half
        // the token on each side: 4 (host) + 4 (system) = 8 to an edge and
        // 4 + 4 = 8 across an item boundary. Vertically the 36 pt capsules
        // ride 8 pt from the strip's top and bottom on their own.
        items[Self.searchID] = Self.plain(
            Self.searchID,
            view: Self.hosted(
                searchHost,
                capsuleWidth: SearchGlass.open,
                capsuleHeight: SearchGlass.height
            )
        )
        items[Self.helpID] = Self.plain(
            Self.helpID,
            view: Self.hosted(
                help,
                capsuleWidth: Layout.titlebarItemSize,
                capsuleHeight: Layout.titlebarItemSize
            )
        )
        items[Self.paneToggleID] = Self.plain(
            Self.paneToggleID,
            view: Self.hosted(
                paneToggle,
                capsuleWidth: Layout.titlebarItemSize,
                capsuleHeight: Layout.titlebarItemSize
            )
        )
        items[Self.paneCloseID] = Self.plain(
            Self.paneCloseID,
            view: Self.hosted(
                paneClose,
                capsuleWidth: Layout.titlebarItemSize,
                capsuleHeight: Layout.titlebarItemSize
            )
        )
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        // The system's space and tracking separator come from the system.
        items[identifier]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // The design's strip: only the search at the trailing edge of the
        // main area (v1's order).
        [.flexibleSpace, Self.searchID, Self.helpID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + Self.sectionIDs
    }

    /// The pane's section exists only while the pane is open (v1 «Hidden
    /// while it is shut» — and its flexible space must go with it, so the
    /// whole section is inserted and removed rather than hidden): inserted
    /// after the base items when the pane opens, taken off when it shuts.
    func setPaneSection(_ present: Bool, in toolbar: NSToolbar) {
        let base = toolbarDefaultItemIdentifiers(toolbar).count
        if present {
            guard toolbar.items.count == base else { return }
            for id in Self.sectionIDs {
                toolbar.insertItem(withItemIdentifier: id, at: toolbar.items.count)
            }
        } else {
            while toolbar.items.count > base {
                toolbar.removeItem(at: toolbar.items.count - 1)
            }
        }
    }

    /// A bordered = false item: no bubble around the view, the bar measures
    /// the view by its constraints (v1's plain items of a fixed size).
    private static func plain(
        _ id: NSToolbarItem.Identifier,
        view: NSView
    ) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.view = view
        item.isBordered = false
        item.visibilityPriority = .high
        return item
    }

    /// Hosts one toolbar capsule: half `Layout.toolbarSpacing` on each side,
    /// top and bottom pinned (the bar centres the 36 pt capsule in its
    /// 52 pt strip — 8 pt above and below). One layout for every item; the
    /// old per-item pads (search trailing 4, toggle leading 3, close
    /// trailing 4) are gone — owner rule 2026-12-13.
    private static func hosted(
        _ view: NSView,
        capsuleWidth: CGFloat,
        capsuleHeight: CGFloat
    ) -> NSView {
        let pad = Layout.toolbarSpacing / 2
        let host = NSView(frame: .zero)
        host.translatesAutoresizingMaskIntoConstraints = false
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        NSLayoutConstraint.activate([
            host.widthAnchor.constraint(
                equalToConstant: capsuleWidth + Layout.toolbarSpacing
            ),
            host.heightAnchor.constraint(equalToConstant: capsuleHeight),
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            view.leadingAnchor.constraint(
                equalTo: host.leadingAnchor, constant: pad
            ),
            host.trailingAnchor.constraint(
                equalTo: view.trailingAnchor, constant: pad
            ),
        ])
        return host
    }
}

/// A sign to click with nothing around it, darker under the pointer.
final class BareButton: NSButton {
    var press: (() -> Void)?

    init(symbol: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: Layout.titlebarItemSize, height: Layout.titlebarItemSize))
        let size = NSImage.SymbolConfiguration(pointSize: Typography.toolbarPaneIconSize, weight: .regular)
        image = (NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(named: symbol))?
            .withSymbolConfiguration(size)
        imagePosition = .imageOnly
        isBordered = false
        contentTintColor = Palette.textPrimary
        alphaValue = Self.rest
        wantsLayer = true
        target = self
        action = #selector(pressed)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Layout.titlebarItemSize, height: Layout.titlebarItemSize)
    }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    @objc private func pressed() { press?() }
    private static let rest: CGFloat = 0.55
    // Quick to come, softer to go, as the «+».
    override func mouseEntered(with event: NSEvent) { Glide.alpha(self, to: 1, law: Motion.faster.eased) }
    override func mouseExited(with event: NSEvent) { Glide.alpha(self, to: Self.rest) }
}

/// The update badge: a replica of the traffic lights' own behaviour. The
/// lights are private hand-drawn widgets with no material of their own, so
/// «1 in 1» means drawing the same thing they draw: a glossy sphere —
/// indigo while the window is key, the lights' gray when it is not — with
/// the black up arrow on it. Under the mouse a soft gray capsule of a
/// tab's height (30 pt) fades in behind and the arrow draws itself on.
private final class UpdateBadgeHost: NSView {
    var action: (() -> Void)?

    /// The lights' sphere: a vertical gradient with a light rim, the same
    /// at every state — only the colour changes with the window's keyness.
    private final class SphereDot: NSView {
        var dimmed = false {
            didSet {
                guard dimmed != oldValue else { return }
                needsDisplay = true
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
            // The lights' inactive gray: a deep flat gray with the same
            // gloss as the coloured state.
            let base = dimmed ? NSColor(white: 0.36, alpha: 1) : NSColor.systemIndigo
            let top = base.blended(withFraction: dimmed ? 0.14 : 0.28, of: .white)?
                .withAlphaComponent(0.95) ?? base
            let middle = base.withAlphaComponent(0.9)
            let foot = base.blended(withFraction: dimmed ? 0.06 : 0.15, of: .black)?
                .withAlphaComponent(0.95) ?? base
            NSGradient(colors: [foot, middle, top])?.draw(in: circle, angle: 90)
            NSColor.white.withAlphaComponent(dimmed ? 0.14 : 0.3).setStroke()
            let rim = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.9, dy: 0.9))
            rim.lineWidth = 0.6
            rim.stroke()
        }
    }

    /// The soft gray hover fill: labelColor at a whisper of alpha.
    private final class HoverFill: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.labelColor.withAlphaComponent(0.07).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private static let dotSize: CGFloat = 14
    private let plate = HoverFill(frame: .zero)
    private let dot = SphereDot(frame: .zero)
    private let arrow = NSImageView(frame: .zero)
    private var signObserver: NSObjectProtocol?
    private var dimmed = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        plate.alphaValue = 0
        addSubview(plate)
        addSubview(dot)
        dot.addSubview(arrow)
        // The symbol scaled into the dot's own box: the canvas is square and
        // symmetric, so the ink lands exactly in the centre.
        let configuration = NSImage.SymbolConfiguration(pointSize: 7.5, weight: .heavy)
            // As see-through as the lights' own signs under the pointer.
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.black.withAlphaComponent(0.5)]))
        arrow.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        arrow.imageScaling = .scaleNone
        // The lights' glyphs take their colour through a blending mode, not
        // as flat ink.
        arrow.wantsLayer = true
        arrow.layer?.compositingFilter = "multiplyBlendMode"
        arrow.setAccessibilityElement(false)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        plate.frame = bounds
        dot.frame = NSRect(
            x: (bounds.width - Self.dotSize) / 2,
            y: (bounds.height - Self.dotSize) / 2,
            width: Self.dotSize,
            height: Self.dotSize
        )
        arrow.frame = dot.bounds
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) { action?() }

    // Quick to come, softer to go, as everywhere in the bar.
    override func mouseEntered(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            plate.animator().alphaValue = 1
        }
        // SF Symbols draws on only what is drawn off: taken off at once,
        // then drawn.
        arrow.removeAllSymbolEffects(animated: false)
        arrow.addSymbolEffect(.drawOff.byLayer, options: .nonRepeating, animated: false)
        DispatchQueue.main.async { [arrow] in
            arrow.addSymbolEffect(.drawOn.byLayer, options: .nonRepeating)
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            plate.animator().alphaValue = 0
        }
    }

    /// The lights follow the window's keyness: gray sphere, dimmed glyph.
    /// (Their glyphs hide; ours only fade — the owner asked for no hiding.)
    private func followWindow(_ active: Bool) {
        guard dimmed != active || dot.dimmed != !active else { return }
        dimmed = active
        dot.dimmed = !active
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            arrow.animator().alphaValue = active ? 1 : 0.45
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let signObserver { NotificationCenter.default.removeObserver(signObserver) }
        signObserver = nil
        guard let window else { return }
        followWindow(window.isKeyWindow)
        let center = NotificationCenter.default
        signObserver = center.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { [weak self] _ in self?.followWindow(true) }
        signObserver = center.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in self?.followWindow(false) }
    }
}
