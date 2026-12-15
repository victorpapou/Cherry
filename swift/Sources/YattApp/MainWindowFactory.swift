import AppKit
import CoreImage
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
            // The badge's centre 36 pt right of the green light's: the
            // owner asked for wider margins both sides (2026-12-15; was
            // 32 as in the sketch).
            let zoom = window.standardWindowButton(.zoomButton)
            titlebar.layoutSubtreeIfNeeded()
            titlebar.addSubview(updateBadge, positioned: .above, relativeTo: nil)
            updateBadge.translatesAutoresizingMaskIntoConstraints = false
            let centre = updateBadge.centerXAnchor.constraint(
                equalTo: zoom?.centerXAnchor ?? titlebar.leadingAnchor, constant: zoom == nil ? 108 : 36)
            // The row of tabs stands by the lights, and gives way to the badge
            // when there is one: its disc, then the lights' own gap.
            let alone = 92 - TabScroller.spill
            let tabs = board.tabScroller.leadingAnchor.constraint(equalTo: titlebar.leadingAnchor, constant: alone)
            titlebar.addSubview(board.tabScroller, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                centre,
                tabs,
                updateBadge.centerYAnchor.constraint(equalTo: lights.centerYAnchor),
                updateBadge.widthAnchor.constraint(equalToConstant: 30),
                updateBadge.heightAnchor.constraint(equalToConstant: 30),
                board.tabScroller.centerYAnchor.constraint(equalTo: lights.centerYAnchor),
            ])
            updateBadge.onShown = { [weak titlebar, weak updateBadge] shown, animated in
                guard let titlebar, let updateBadge else { return }
                titlebar.layoutSubtreeIfNeeded()
                let beside = updateBadge.frame.midX + 25.5 - TabScroller.spill
                let target = shown ? beside : alone
                guard animated else { return tabs.constant = target }
                Glide.value(tabs, "leading", from: tabs.constant, to: target,
                            law: PointSpring(spring: Motion.slow.bouncy1)) {
                    tabs.constant = $0
                    titlebar.layoutSubtreeIfNeeded()
                }
            }
            updateBadge.follow()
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
        // The frame remembers itself across launches (owner 2026-12-15);
        // the smaller size stands only for the first run. A snapshot build
        // keeps the design size.
        if autosave {
            window.setFrameAutosaveName("Main")
            if UserDefaults.standard.object(forKey: "NSWindow Frame Main") == nil {
                window.setContentSize(NSSize(width: Layout.windowFirstWidth, height: Layout.windowFirstHeight))
                window.center()
            }
        } else {
            window.setContentSize(NSSize(width: Layout.windowWidth, height: Layout.windowHeight))
            window.center()
        }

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

/// The update badge (owner's sketch, 2026-12-14): a glowing disc with a white
/// arrow, there only while a newer version is known. Out of focus it is the
/// same in greys; at work the arrow gives way to a turning ring.
final class UpdateBadgeHost: NSView {
    var action: (() -> Void)?

    /// The soft gray hover fill: labelColor at a whisper of alpha.
    private final class HoverFill: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.labelColor.withAlphaComponent(0.07).setFill()
            NSBezierPath.smooth(bounds, radius: bounds.height / 2).fill()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private static let dotSize: CGFloat = 14
    private let plate = HoverFill(frame: .zero)
    private let halo = NSImageView()
    private let core = NSImageView()
    private let ring = CAShapeLayer()
    /// Told when the badge comes or goes, and whether to travel there.
    var onShown: ((Bool, Bool) -> Void)?
    private var shown = false
    private var statusObserver: NSObjectProtocol?

    // MARK: The plate, layer for layer as in Sketch («App Update Button»,
    // `1E36A514-…`) with the owner's colours: «Frame 3» the halo —
    // systemBlue, 24 × 20, continuous corners at the full radius, glass
    // blur 3; «Frame 2» the core — systemTeal→systemCyan, 20 × 16, the
    // layer at 0.8, glass blur 1.5; over both the white glyph with the
    // blue shadow. The Difference blend the Sketch layer carries is
    // dropped (owner 2026-12-15: on the light theme it inverts), the halo
    // is just the blurred plate. Sketch's glass blur is drawn here as a
    // gaussian of the same radius.

    private static func canvas(_ side: CGFloat, _ draw: (CGContext) -> Void) -> NSImage {
        let scale: CGFloat = 3
        let context = CGContext(
            data: nil, width: Int(side * scale), height: Int(side * scale),
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(context)
        NSGraphicsContext.restoreGraphicsState()
        return NSImage(cgImage: context.makeImage()!, size: NSSize(width: side, height: side))
    }

    /// A gaussian whose radius is the Sketch blur, at the screen scale.
    private static func blurred(_ image: NSImage, radius: CGFloat) -> NSImage {
        let source = CIImage(data: image.tiffRepresentation!)!
        let soft = source.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": radius * 3])
        let output = CIContext().createCGImage(soft, from: source.extent)!
        return NSImage(cgImage: output, size: image.size)
    }

    /// Out of focus only the colour goes, as on the lights.
    private static func greyed(_ image: NSImage) -> NSImage {
        let source = CIImage(data: image.tiffRepresentation!)!
        let grey = source.applyingFilter("CIColorControls", parameters: ["inputSaturation": 0])
        return NSImage(cgImage: CIContext().createCGImage(grey, from: source.extent)!, size: image.size)
    }

    /// «Frame 3», sharp; the canvas is roomy enough for its blur.
    static let haloSize = CGSize(width: 24, height: 20)

    /// Every plate is drawn in its own theme — the system colours differ
    /// between them — then blurred. On the light theme the halo stands
    /// back at half opacity (owner 2026-12-15). Built once per kind.
    private static var plates: [String: NSImage] = [:]

    private static func plate(halo: Bool, dark: Bool, dimmed: Bool) -> NSImage {
        let key = "\(halo ? "halo" : "core") \(dark ? "dark" : "light") \(dimmed ? "grey" : "full")"
        if let made = plates[key] { return made }
        var sharp: NSImage!
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            sharp = halo ? canvas(44) { _ in
                let rect = CGRect(
                    x: 22 - haloSize.width / 2, y: 22 - haloSize.height / 2,
                    width: haloSize.width, height: haloSize.height
                )
                (dark ? NSColor.systemBlue : NSColor.systemBlue.withAlphaComponent(0.5)).setFill()
                NSBezierPath.smooth(rect, radius: rect.height / 2).fill()
            } : canvas(30) { _ in
                let core = CGRect(x: 5, y: 7, width: 20, height: 16)
                NSBezierPath.smooth(core, radius: core.height / 2).addClip()
                NSGradient(colors: [
                    NSColor.systemTeal.withAlphaComponent(0.8),
                    NSColor.systemCyan.withAlphaComponent(0.8),
                ])!.draw(
                    from: NSPoint(x: core.midX, y: core.maxY),
                    to: NSPoint(x: core.midX, y: core.maxY - core.height * 0.3611),
                    options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation]
                )
            }
        }
        let soft = blurred(sharp, radius: halo ? 3 : 1.5)
        let made = dimmed ? greyed(soft) : soft
        plates[key] = made
        return made
    }

    /// The glyph, `arrow.up` at 9 heavy, white, with the system-blue shadow
    /// Sketch puts under it: down 2, blur 6, baked into the canvas so
    /// nothing clips.
    static let glyphImage: NSImage = canvas(30) { context in
        let symbol = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)!
            .withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 9, weight: .heavy)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [.white])))!
        context.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: NSColor.systemBlue.cgColor)
        symbol.draw(
            in: CGRect(
                x: (30 - symbol.size.width) / 2, y: (30 - symbol.size.height) / 2,
                width: symbol.size.width, height: symbol.size.height
            ), from: .zero, operation: .sourceOver, fraction: 1
        )
    }
    private var hovered = false
    private var drawing = false
    /// Rounds of the arrow's drawing, for the tests.
    private(set) var rounds = 0
    private let arrow = NSImageView(frame: .zero)
    private var signObservers: [NSObjectProtocol] = []
    private var dimmed = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        plate.alphaValue = 0
        addSubview(plate)
        addSubview(halo)
        addSubview(core)
        addSubview(arrow)
        wantsLayer = true
        ring.path = {
            let path = CGMutablePath()
            path.addArc(center: .zero, radius: 4, startAngle: 0, endAngle: .pi * 1.5, clockwise: false)
            return path
        }()
        ring.fillColor = nil
        ring.strokeColor = NSColor.white.withAlphaComponent(0.85).cgColor
        ring.lineWidth = 1.75
        ring.lineCap = .round
        ring.opacity = 0
        ring.zPosition = 1
        layer?.addSublayer(ring)
        isHidden = true
        alphaValue = 0
        statusObserver = NotificationCenter.default.addObserver(
            forName: UpdateStatus.changed, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.follow() } }
        // The glyph with its blue shadow, both baked into the canvas.
        arrow.image = Self.glyphImage
        arrow.imageScaling = .scaleNone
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
        // The hover fill wraps the plates with one even padding and stands
        // the height of the tab plates: all derived from the halo, nothing
        // literal.
        let pad = (bounds.height - Self.haloSize.height) / 2
        plate.frame = CGRect(
            x: bounds.midX - Self.haloSize.width / 2 - pad, y: bounds.minY,
            width: Self.haloSize.width + 2 * pad, height: bounds.height
        )
        // The halo's canvas is bigger than the host, for its blur; the rest
        // sit on the host's own bounds.
        halo.frame = bounds.insetBy(dx: -7, dy: -7)
        core.frame = bounds
        arrow.frame = bounds
        ring.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    /// Takes up the updater's word: there or not, at work or not.
    func follow() {
        let busy = UpdateStatus.busy
        arrow.alphaValue = busy ? 0 : (dimmed ? 0.6 : 1)
        ring.opacity = busy ? 1 : 0
        if busy, ring.animation(forKey: "turn") == nil {
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.byValue = -2 * Double.pi
            turn.duration = 0.8
            turn.repeatCount = .infinity
            turn.isRemovedOnCompletion = false
            ring.add(turn, forKey: "turn")
        } else if !busy {
            ring.removeAnimation(forKey: "turn")
        }
        let wanted = UpdateStatus.available
        let changed = wanted != shown
        shown = wanted
        let animated = changed && window?.isVisible == true
        onShown?(wanted, animated)
        guard changed else { return }
        if wanted { isHidden = false }
        let gone = { [weak self] in if let self, !self.shown { self.isHidden = true } }
        if animated {
            Glide.alpha(self, to: wanted ? 1 : 0, law: Motion.slow.eased, done: gone)
        } else {
            alphaValue = wanted ? 1 : 0
            gone()
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    // The clicks are the badge's, not its pictures'.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func mouseDown(with event: NSEvent) { action?() }

    // Quick to come, softer to go, as everywhere in the bar.
    override func mouseEntered(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            plate.animator().alphaValue = 1
        }
        // SF Symbols draws on only what is drawn off: taken off at once,
        // then drawn.
        hovered = true
        if !drawing { drawRound() }
    }

    /// Off and on again, round after round while the pointer stays; the round
    /// under way is always finished, so the arrow ends drawn.
    private func drawRound() {
        drawing = true
        arrow.addSymbolEffect(.drawOff.byLayer, options: .nonRepeating)
        // AppKit tells nothing of an effect's end: each half is given its time.
        after(0.55) { badge in
            badge.arrow.addSymbolEffect(.drawOn.byLayer, options: .nonRepeating)
            badge.after(0.75) { badge in
                badge.arrow.removeAllSymbolEffects(animated: false)
                badge.rounds += 1
                badge.drawing = false
                if badge.hovered, badge.window != nil { badge.drawRound() }
            }
        }
    }

    private func after(_ seconds: Double, _ step: @escaping (UpdateBadgeHost) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if let self { step(self) }
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            plate.animator().alphaValue = 0
        }
    }

    /// Out of focus only the colour goes, as on the lights.
    func followWindow(_ active: Bool) {
        guard dimmed == active else { return }
        dimmed = !active
        refreshPlates()
        arrow.alphaValue = UpdateStatus.busy ? 0 : (active ? 1 : 0.6)
    }

    /// Out of focus only the colour goes, as on the lights: the shadow
    /// baked into the glyph greys with the plates.
    static let greyGlyph = greyed(glyphImage)

    /// Puts the plates up for the theme and the window's attention.
    func refreshPlates() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        halo.image = Self.plate(halo: true, dark: dark, dimmed: dimmed)
        core.image = Self.plate(halo: false, dark: dark, dimmed: dimmed)
        arrow.image = dimmed ? Self.greyGlyph : Self.glyphImage
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        signObservers.forEach(NotificationCenter.default.removeObserver)
        signObservers = []
        guard let window else { return }
        followWindow(window.isKeyWindow)
        refreshPlates()
        let center = NotificationCenter.default
        signObservers.append(center.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.followWindow(true) } })
        signObservers.append(center.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.followWindow(false) } })
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshPlates()
    }
}
