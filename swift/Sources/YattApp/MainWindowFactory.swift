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
    static let splitAutosaveName = "cherry.main.split"
    /// Collapsed state is mirrored separately so the pane comes back exactly
    /// as the user left it (the autosave frames also carry it).
    static let collapsedKey = "cherry.main.inspectorCollapsed"
    /// Pane width in points, saved on every split resize.
    static let widthKey = "cherry.main.inspectorWidth"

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
        fileprivate var fullScreen: FullScreenChrome?
        /// The optional sidebar (`Sidebar.swift`), made when first asked for.
        var sidebar: (item: NSSplitViewItem, list: SidebarViewController)?
        var sidebarWatches: [Any] = []
        var sidebarStore: BoardStore?
        /// The archive over the board, when the sidebar is away.
        /// ⌘P's own, which the archive stands in too.
        var palette = CommandPalette()
        var archivePopup: ArchiveWindow? { didSet { dressArchiveButton() } }
        weak var archiveButton: NSView?
        /// Its place in the bar, gone with it once it has faded.
        var archiveItem: NSToolbarItem? { window.toolbar?.items.first { $0.itemIdentifier == BoardToolbarDelegate.archiveID } }
        var archiveShutAt: TimeInterval = 0

        /// The scene's own callback (the AppDelegate wires it to the
        /// update check).
        var onCheckUpdates: (() -> Void)?
        var onOpenNote: ((NoteEntry) -> Void)?
        var onOpenNoteWindow: ((NoteEntry) -> Void)?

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
        var isInspectorShown: Bool { !inspectorItem.isCollapsed }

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
                ) { [weak self] _, change in
                    MainActor.assumeIsolated {
                        self?.persistPaneState()
                        if change.newValue == true { self?.pane.closeVideos() }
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
    private static func seedSplitAutosave(width: CGFloat, collapsed: Bool, sidebar: Bool) {
        let total = Layout.windowWidth
        let height = Layout.windowHeight
        let lead = sidebar ? SidebarPreference.width : 0
        let mainWidth = max(total - width - lead, 0)
        var frames: [String]
        if collapsed {
            frames = [
                String(format: "%.6f, 0.000000, %.6f, %.6f, NO, NO", lead, total - lead, height),
                String(format: "%.6f, 0.000000, %.6f, %.6f, YES, NO", total, width, height),
            ]
        } else {
            frames = [
                String(format: "%.6f, 0.000000, %.6f, %.6f, NO, NO", lead, mainWidth, height),
                String(format: "%.6f, 0.000000, %.6f, %.6f, NO, NO", lead + mainWidth, width, height),
            ]
        }
        if sidebar {
            frames.insert(String(format: "0.000000, 0.000000, %.6f, %.6f, NO, NO", lead, height), at: 0)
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
            seedSplitAutosave(width: paneWidth, collapsed: paneCollapsed, sidebar: SidebarPreference.isOn)
        }

        let window = MainWindow(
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
        window.title = "Cherry"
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
        // The system's unified bar carries «?» at the trailing edge of the
        // main area and the pane's toggle/close in its own
        // section after the system's inspector tracking separator. The bar,
        // its height and the traffic-light insets are the system's — the
        // lights sit in the bar, not pressed to the board's corner. The
        // header (title, play, 🍅) stays in the board, below the bar, as in
        // the mock («он в макете идет ПОСЛЕ тулбара»).
        // No glass of its own: a bare sign, as the «+» beside the spaces
        // (owner 2026-12-14).
        let paneToggle = BareButton(symbol: "interface.window.on.rectangle.dashed", hoverPadding: 0)
        let paneClose = BareButton(symbol: SymbolName.xmark, hoverPadding: 0)
        // The archive stays in the bar, where «?» stood; what it borrows from
        // the footer buttons is the interactive glass itself (owner 2026-12-21).
        let archive = GlassButton(
            frame: .zero,
            glyphs: [
                .init(
                    content: .symbol("archivebox"),
                    size: Typography.toolbarPaneIconSize,
                    color: Palette.headerGlyph,
                    frame: CGRect(x: 10, y: 10, width: 16, height: 16)
                ),
            ],
            style: .glass
        )
        archive.setAccessibilityElement(true)
        archive.setAccessibilityRole(.button)
        archive.setAccessibilityLabel(L10n.Sidebar.archive)
        archive.toolTip = L10n.Sidebar.archive
        archive.setAction { [weak board] in board?.onArchive?() }
        // Кнопка Славика (owner 2026-12-18): отдельная кнопка со своей
        // логикой и анимацией, только с личной настройкой.
        // The update badge: the traffic lights' own material — a painted
        // gradient sphere, not glass — with a black up arrow on it (owner
        // 2026-12-14). It stands right of the green light with the same gap
        // as between the lights themselves; under the mouse a soft gray
        // plate of a tab's height fades in behind the dot.
        let updateBadge = UpdateBadgeHost()
        updateBadge.setAccessibilityElement(true)
        updateBadge.setAccessibilityRole(.button)
        updateBadge.setAccessibilityLabel(L10n.Chrome.checkUpdates)
        updateBadge.toolTip = L10n.Chrome.checkUpdates
        paneToggle.setAccessibilityLabel(L10n.Chrome.openOwnWindow)
        paneToggle.toolTip = L10n.Chrome.openOwnWindow
        paneToggle.press = { [weak board] in board?.onPopOut?() }
        // While the pane is open the close button closes it; when shut, the
        // whole section hides (the menu's ⌘⌥I brings the pane back).
        paneClose.press = { [weak split] in split?.toggleInspector(nil) }

        // The open task's folded header, at the head of its pane: the small
        // box and the title beside it once the page's own head scrolls away.
        let paneCheck = FoldedTaskHeader()
        paneCheck.check.press = { [weak pane] in pane?.tickTitle() }
        pane.barCheck = { [weak paneCheck] done, title in
            paneCheck?.update(done: done, title: title)
        }
        pane.barCheck?(nil, nil)
        pane.onWidth = { [weak paneCheck] in paneCheck?.fit(pane: $0) }
        let paneStep = PaneStepper()
        paneStep.step = { [weak pane] in pane?.step($0) }
        pane.onPlace = { [weak paneCheck, weak paneStep] place in
            paneCheck?.place.set(place)
            paneStep?.set(place)
        }

        let delegate = BoardToolbarDelegate(
            paneCheck: paneCheck,
            paneStep: paneStep,
            archive: archive,
            paneToggle: paneToggle,
            paneClose: paneClose
        )
        // Toolbars of one identifier mirror each other: a test or snapshot
        // window gets its own.
        let toolbar = NSToolbar(identifier: autosave ? "cherry.toolbar" : "cherry.toolbar.\(UUID().uuidString)")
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
        var mountTabs: (NSView, Bool) -> Void = { _, _ in }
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
            // when there is one: its disc, then the lights' own gap. The road
            // bleeds 8 pt past its visible edges (owner 2026-12-16: «-mx-8
            // px-8»), so the visible edge stays at 96 (a little
            // farther from the lights and the badge, owner 2026-12-17).
            // In full screen the lights are away and the row stands at the
            // bar's own margin (owner 2026-12-20).
            // In full screen the row stands at the bar's own margin.
            let windowedEdge: CGFloat = 96
            var edge = windowedEdge
            var badged = false
            var tabs: NSLayoutConstraint?
            var placed: [NSLayoutConstraint] = []
            let place: (Bool) -> Void = { [weak updateBadge, weak board] animated in
                guard let updateBadge, let tabs, let bar = updateBadge.superview else { return }
                bar.layoutSubtreeIfNeeded()
                let alone = edge - TabScroller.spill
                let beside = updateBadge.frame.midX + 29.5 - TabScroller.spill
                // The row's room shrinks by the step the row moved right, or
                // the pinned «+» at its tail ends over the search (owner
                // 2026-12-15).
                board?.tabScroller.headroom = badged ? beside - alone : 0
                let target = badged ? beside : alone
                guard animated else { return tabs.constant = target }
                Glide.value(tabs, "leading", from: tabs.constant, to: target,
                            law: PointSpring(spring: Motion.slow.bouncy1)) { [weak bar] in
                    tabs.constant = $0
                    bar?.layoutSubtreeIfNeeded()
                }
            }
            // Always on the window itself, a fixed way under its top: held by
            // the lights they jumped as the bar changed (owner 2026-12-20).
            titlebar.layoutSubtreeIfNeeded()
            let light = zoom?.frame.midX ?? 0
            mountTabs = { [weak board, weak updateBadge, weak window] _, full in
                guard let board, let updateBadge, let head = window?.contentView?.superview else { return }
                NSLayoutConstraint.deactivate(placed)
                // Sketch: the sign in the open tab's plate stands on the line
                // of the column icons (owner 2026-12-20).
                edge = full ? Layout.columnHeaderPadX - 9 : windowedEdge
                board.headRoom = windowedEdge - edge
                board.barAway = full
                updateBadge.translatesAutoresizingMaskIntoConstraints = false
                if board.tabScroller.superview !== head {
                    head.addSubview(board.tabScroller, positioned: .above, relativeTo: nil)
                    head.addSubview(updateBadge, positioned: .above, relativeTo: nil)
                }
                // Alone in full screen, the badge's disc stands on the margin.
                let centre = updateBadge.centerXAnchor.constraint(
                    equalTo: head.leadingAnchor, constant: full ? edge + 7 : light + 36)
                let leading = board.tabScroller.leadingAnchor.constraint(
                    equalTo: head.leadingAnchor, constant: edge - TabScroller.spill)
                tabs = leading
                placed = [
                    centre, leading,
                    head.topAnchor.anchorWithOffset(to: board.tabScroller.centerYAnchor)
                        .constraint(equalToConstant: Layout.titlebarHeight / 2),
                    updateBadge.centerYAnchor.constraint(equalTo: board.tabScroller.centerYAnchor),
                    updateBadge.widthAnchor.constraint(equalToConstant: 30),
                    updateBadge.heightAnchor.constraint(equalToConstant: 30),
                ]
                NSLayoutConstraint.activate(placed)
                place(false)
            }
            updateBadge.onShown = { shown, animated in
                badged = shown
                place(animated)
            }
            mountTabs(titlebar, false)
            updateBadge.follow()
        }
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none

        window.contentViewController = split
        // One footer for the whole window, above the split and the inspector:
        // opening the pane no longer moves the search or the timer (owner
        // 2026-12-21). Empty points of the overlay fall through.
        if let content = window.contentView, let chrome = content.superview {
            board.footer.translatesAutoresizingMaskIntoConstraints = false
            chrome.addSubview(board.footer, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                // Past the sidebar: its foot holds the settings.
                board.footer.leadingAnchor.constraint(equalTo: board.safeAreaLayoutGuide.leadingAnchor),
                board.footer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                board.footer.topAnchor.constraint(equalTo: content.topAnchor),
                board.footer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
        }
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
        board.filterItem = delegate.filterItem
        scene.archiveButton = archive
        board.onLibraryShown = { [weak scene] _ in scene?.dressArchiveButton() }
        if let ask = delegate.control(BoardToolbarDelegate.archiveID),
           let toggle = delegate.control(BoardToolbarDelegate.paneToggleID),
           let check = delegate.control(BoardToolbarDelegate.paneCheckID),
           let step = delegate.control(BoardToolbarDelegate.paneStepID),
           let close = delegate.control(BoardToolbarDelegate.paneCloseID) {
            let chrome = FullScreenChrome(
                window: window, split: split, help: ask,
                toggle: toggle, close: close, check: check, step: step, tabs: mountTabs)
            scene.fullScreen = chrome
            window.delegate = chrome
        }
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

        board.onArchive = { [weak scene] in scene?.pressArchive() }
        // Snapshot and test windows (no autosave) keep the plain window.
        scene.installSidebar(store: store, restore: autosave)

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
final class BoardToolbarDelegate: NSObject, NSToolbarDelegate {
    static let paneToggleID = NSToolbarItem.Identifier("cherry.paneToggle")
    static let paneCloseID = NSToolbarItem.Identifier("cherry.paneClose")
    static let paneCheckID = NSToolbarItem.Identifier("cherry.paneCheck")
    static let paneStepID = NSToolbarItem.Identifier("cherry.paneStep")
    /// The system's inspector tracking separator (its identifier is a stable
    /// string constant; the split view controller manages the item itself).
    private static let inspectorSeparatorID = NSToolbarItem.Identifier(
        rawValue: "NSToolbarInspectorTrackingSeparatorItemIdentifier"
    )

    /// The pane's own section: the separator, a flexible space across the
    /// pane's width, then «в отдельном окне» right beside the close, 8 apart
    /// like any two neighbours (owner 2026-12-14).
    private static let sectionIDs: [NSToolbarItem.Identifier] = [
        inspectorSeparatorID, paneCheckID, .flexibleSpace, paneStepID, paneToggleID, paneCloseID,
    ]

    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]

    static let archiveID = NSToolbarItem.Identifier("cherry.archive")
    /// The archive's filter, there only over its page; the page brings the
    /// button (`BoardView.filterItem`).
    static let filterID = NSToolbarItem.Identifier("cherry.archiveFilter")
    var filterItem: NSToolbarItem? { items[Self.filterID] }

    init(paneCheck: FoldedTaskHeader, paneStep: PaneStepper, archive: GlassButton, paneToggle: BareButton, paneClose: BareButton) {
        super.init()
        items[Self.paneCheckID] = Self.plain(
            Self.paneCheckID,
            view: Self.hosted(
                paneCheck,
                capsuleWidth: FoldedTaskHeader.width,
                capsuleHeight: Layout.titlebarItemSize
            )
        )

        // Owner rule 2026-12-13 (`Layout.toolbarSpacing`): the same 8 pt
        // between unlike neighbouring elements of the bar and from an end
        // button to the window's or pane's edge, on all sides — one token,
        // no per-button corrections. A group of buttons uses the tighter
        // `Layout.buttonGap`. The system's bar itself insets plain
        // items ~4 pt (measured on the @2x screenshot) and adds nothing
        // between two plain items, so every host pads its capsule by half
        // the token on each side: 4 (host) + 4 (system) = 8 to an edge and
        // 4 + 4 = 8 across an item boundary. Vertically the 36 pt capsules
        // ride 8 pt from the strip's top and bottom on their own.
        items[Self.archiveID] = Self.plain(
            Self.archiveID,
            view: Self.hosted(
                archive,
                capsuleWidth: Layout.titlebarItemSize,
                capsuleHeight: Layout.titlebarItemSize
            )
        )
        let slot = NSView()
        slot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            slot.widthAnchor.constraint(equalToConstant: Layout.titlebarItemSize + Layout.toolbarSpacing),
            slot.heightAnchor.constraint(equalToConstant: Layout.titlebarItemSize),
        ])
        let filter = Self.plain(Self.filterID, view: slot)
        filter.isHidden = true
        items[Self.filterID] = filter
        let paneGapPad = Layout.buttonGap / 2
        items[Self.paneStepID] = Self.plain(
            Self.paneStepID,
            view: Self.hosted(
                paneStep,
                capsuleWidth: PaneStepper.width,
                capsuleHeight: Layout.titlebarItemSize,
                leadingPad: 0, trailingPad: 0
            )
        )
        items[Self.paneToggleID] = Self.plain(
            Self.paneToggleID,
            view: Self.hosted(
                paneToggle,
                capsuleWidth: Layout.titlebarItemSize,
                capsuleHeight: Layout.titlebarItemSize,
                trailingPad: paneGapPad
            )
        )
        items[Self.paneCloseID] = Self.plain(
            Self.paneCloseID,
            view: Self.hosted(
                paneClose,
                capsuleWidth: Layout.titlebarItemSize,
                capsuleHeight: Layout.titlebarItemSize,
                leadingPad: paneGapPad
            )
        )
    }

    /// The control inside an item, and its holder.
    func control(_ id: NSToolbarItem.Identifier) -> FullScreenChrome.Control? {
        guard let holder = items[id]?.view, let view = holder.subviews.first else { return nil }
        return FullScreenChrome.Control(view: view, holder: holder)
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
        // The design's strip: only the archive at the trailing edge of the
        // main area; the search stands at the window's foot (owner 2026-12-21).
        return [.flexibleSpace, Self.archiveID, Self.filterID]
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

    /// Hosts one toolbar capsule: half the bar's gap on each side,
    /// top and bottom pinned (the bar centres the 36 pt capsule in its
    /// 52 pt strip — 8 pt above and below). The pane's pair may narrow only
    /// the pads that face each other; the outer edges keep the bar's token.
    private static func hosted(
        _ view: NSView,
        capsuleWidth: CGFloat,
        capsuleHeight: CGFloat,
        leadingPad: CGFloat? = nil,
        trailingPad: CGFloat? = nil
    ) -> NSView {
        let pad = Layout.toolbarSpacing / 2
        let leading = leadingPad ?? pad
        let trailing = trailingPad ?? pad
        let host = NSView(frame: .zero)
        host.translatesAutoresizingMaskIntoConstraints = false
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        NSLayoutConstraint.activate([
            host.widthAnchor.constraint(
                equalToConstant: capsuleWidth + leading + trailing
            ),
            host.heightAnchor.constraint(equalToConstant: capsuleHeight),
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            view.leadingAnchor.constraint(
                equalTo: host.leadingAnchor, constant: leading
            ),
            host.trailingAnchor.constraint(
                equalTo: view.trailingAnchor, constant: trailing
            ),
        ])
        return host
    }
}

/// A sign to click with nothing around it, darker under the pointer.
final class BareButton: PressHoldButton {
    var press: (() -> Void)?
    /// Our hover ink on the bare signs too (owner 2026-12-21): the capsule
    /// stands the shade's padding inside, as on the glass neighbours.
    private let shade: HoverShade
    /// Over or held, for a button whose ink another draws: half of a pair.
    var onInk: (() -> Void)?
    private(set) var over = false {
        didSet { onInk?() }
    }

    /// Its own ink goes; the pair's takes its place.
    func dropShade() {
        shade.shows = { false }
        onPressHoldChanged = { [weak self] _ in self?.onInk?() }
    }

    /// `lean` draws the sign that far right of the middle, for half of a
    /// pair. In the picture itself: moving the button's bounds moves nothing.
    init(
        symbol: String, hoverPadding: CGFloat = 0, pointSize: CGFloat = Typography.toolbarPaneIconSize,
        lean: CGFloat = 0
    ) {
        let size = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        let image = (NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(named: symbol))?
            .withSymbolConfiguration(size)
        shade = HoverShade(hoverPadding: hoverPadding)
        super.init(frame: NSRect(x: 0, y: 0, width: Layout.titlebarItemSize, height: Layout.titlebarItemSize))
        self.image = lean == 0 ? image : image.map { Self.leaning($0, by: lean) }
        imagePosition = .imageOnly
        isBordered = false
        contentTintColor = Palette.textPrimary
        alphaValue = Self.rest
        wantsLayer = true
        target = self
        action = #selector(pressed)
        shade.frame = bounds
        shade.autoresizingMask = [.width, .height]
        addSubview(shade)
        shade.pressing = { [weak self] in self?.isHighlighted == true }
        onEndPress = { [weak self] event in
            guard let self else { return }
            shade.paint()
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            over = inside
            Glide.alpha(self, to: !isEnabled ? Self.off : inside ? 1 : Self.rest, law: Motion.faster.eased)
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    private static func leaning(_ sign: NSImage, by lean: CGFloat) -> NSImage {
        let size = sign.size
        let canvas = NSImage(size: NSSize(width: size.width + 2 * abs(lean), height: size.height), flipped: false) { _ in
            sign.draw(in: NSRect(origin: NSPoint(x: max(0, 2 * lean), y: 0), size: size))
            return true
        }
        canvas.isTemplate = true
        return canvas
    }

    @objc private func pressed() { press?() }
    private static let rest: CGFloat = 0.55
    // Quick to come, softer to go, as the «+».
    override func mouseEntered(with event: NSEvent) {
        over = true
        if isEnabled { Glide.alpha(self, to: 1, law: Motion.faster.eased) }
    }

    /// Nothing to press: it steps back and shows no hover.
    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            shade.isHidden = !isEnabled
            onInk?()
            Glide.alpha(self, to: isEnabled ? Self.rest : Self.off, law: Motion.fast.eased)
        }
    }

    private static let off: CGFloat = 0.2

    override func mouseExited(with event: NSEvent) {
        // A press carried outside keeps the hover look until the release,
        // exactly as the glass buttons' ink does.
        guard !isHighlighted else { return }
        over = false
        guard isEnabled else { return }
        Glide.alpha(self, to: Self.rest)
    }
}

/// The update badge (owner's sketch, 2026-12-14): a glowing disc with a white
/// arrow, there only while a newer version is known, with small dots adrift
/// around it. Out of focus it is the same in light greys; at work the arrow gives way to a turning ring.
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
    /// The dots adrift around the disc (owner 2026-12-17: Telegram's spoiler,
    /// only lighter).
    private let dust = CALayer()
    private var keyObservers: [NSObjectProtocol] = []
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

    fileprivate static func canvas(_ side: CGFloat, _ draw: (CGContext) -> Void) -> NSImage {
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
    fileprivate static func blurred(_ image: NSImage, radius: CGFloat) -> NSImage {
        let source = CIImage(data: image.tiffRepresentation!)!
        let soft = source.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": radius * 3])
        let output = CIContext().createCGImage(soft, from: source.extent)!
        return NSImage(cgImage: output, size: image.size)
    }

    /// «Frame 3», sharp; the canvas is roomy enough for its blur.
    static let haloSize = CGSize(width: 24, height: 20)

    /// Every plate is drawn in its own theme — the system colours differ
    /// between them — then blurred. On the light theme the halo stands
    /// back at half opacity (owner 2026-12-15). Built once per kind.
    private static var plates: [String: NSImage] = [:]
    private static func plate(halo: Bool, dark: Bool, active: Bool, tone: UpdateTone) -> NSImage {
        let key = "\(halo ? "halo" : "core") \(dark ? "dark" : "light") \(active) \(tone.rawValue)"
        if let made = plates[key] { return made }
        var sharp: NSImage!
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            sharp = halo ? canvas(44) { _ in
                let rect = CGRect(
                    x: 22 - haloSize.width / 2, y: 22 - haloSize.height / 2,
                    width: haloSize.width, height: haloSize.height
                )
                let tint = active ? tone.halo : grey(dark: dark)
                (dark ? tint : tint.withAlphaComponent(0.5)).setFill()
                NSBezierPath.smooth(rect, radius: rect.height / 2).fill()
            } : canvas(30) { _ in
                let core = CGRect(x: 5, y: 7, width: 20, height: 16)
                NSBezierPath.smooth(core, radius: core.height / 2).addClip()
                NSGradient(colors: [
                    (active ? tone.core[0] : grey(dark: dark)).withAlphaComponent(0.8),
                    (active ? tone.core[1] : grey(dark: dark)).withAlphaComponent(0.8),
                ])!.draw(
                    from: NSPoint(x: core.midX, y: core.maxY),
                    to: NSPoint(x: core.midX, y: core.maxY - core.height * 0.3611),
                    options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation]
                )
            }
        }
        let soft = blurred(sharp, radius: halo ? 3 : 1.5)
        plates[key] = soft
        return soft
    }

    /// The blue's stand-in out of focus: the system grey, lifted towards
    /// white (owner 2026-12-17: lighter than it was).
    fileprivate static func grey(dark: Bool) -> NSColor {
        NSColor.systemGray.highlight(withLevel: dark ? 0.25 : 0.4) ?? .systemGray
    }

    /// The glyph, `arrow.up` (a lock while read-only) at 9 heavy, white,
    /// with a shadow of the tone Sketch puts under it: down 2, blur 6, baked
    /// into the canvas so nothing clips. In a dev build (owner 2026-12-17)
    /// a small «DEV» stands for it, so a local build never poses as a
    /// numbered release.
    private static func glyphs(_ tone: UpdateTone) -> (active: NSImage, idle: NSImage) {
        AppVersion.isDevBuild
            ? (devGlyph(shadow: tone.halo), devGlyph(shadow: .systemGray))
            : (glyph(tone.symbol, shadow: tone.halo), glyph(tone.symbol, shadow: .systemGray))
    }

    /// SF Pro Rounded at a weight; the plain system font as the fallback.
    fileprivate static func roundedFont(_ size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let descriptor = NSFont.systemFont(ofSize: size, weight: weight)
            .fontDescriptor.withDesign(.rounded)
        return descriptor.flatMap { NSFont(descriptor: $0, size: size) }
            ?? NSFont.systemFont(ofSize: size, weight: weight)
    }

    private static func devGlyph(shadow: NSColor) -> NSImage { canvas(30) { context in
        let size: CGFloat = 9
        let text = NSAttributedString(string: "DEV", attributes: [
            .font: roundedFont(size, weight: .heavy),
            .foregroundColor: NSColor.white,
        ])
        context.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: shadow.cgColor)
        let frame = text.size()
        text.draw(in: CGRect(
            x: (30 - frame.width) / 2, y: (30 - frame.height) / 2,
            width: frame.width, height: frame.height
        ))
    } }

    private static func glyph(_ name: String, shadow: NSColor) -> NSImage { canvas(30) { context in
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)!
            .withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 9, weight: .heavy)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [.white])))!
        context.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: shadow.cgColor)
        symbol.draw(
            in: CGRect(
                x: (30 - symbol.size.width) / 2, y: (30 - symbol.size.height) / 2,
                width: symbol.size.width, height: symbol.size.height
            ), from: .zero, operation: .sourceOver, fraction: 1
        )
    } }

    /// The disc's «DEV», the arrow's own point size (owner 2026-12-17): SF Pro
    /// Rounded heavy, white, with the disc's blue shadow.
    static func devDiscGlyph(shadow: NSColor) -> NSImage { canvas(90) { context in
        let size: CGFloat = 26
        let text = NSAttributedString(string: "DEV", attributes: [
            .font: roundedFont(size, weight: .heavy),
            .foregroundColor: NSColor.white,
        ])
        context.setShadow(offset: CGSize(width: 0, height: -4), blur: 12, color: shadow.cgColor)
        let frame = text.size()
        text.draw(in: CGRect(
            x: (90 - frame.width) / 2, y: (90 - frame.height) / 2,
            width: frame.width, height: frame.height
        ))
    } }

    /// Hangs the white specks, each on its own slow loop: it drifts along a
    /// soft curve, coming out of nothing and going back (owner 2026-12-17:
    /// floating, not ticking). Reduce Motion: none at all.
    private func refreshDust(dark: Bool) {
        let wanted = shown && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Specks already afloat are left alone: focus must not restart them.
        let kind = wanted ? (dark ? "dark" : "light") : nil
        guard dust.name != kind else { return }
        dust.name = kind
        dust.sublayers = nil
        guard wanted else { return }
        // White shows on a dark bar anywhere; on a light one only over the
        // disc, so there the specks float on it.
        Self.float(in: dust, reach: dark ? 11...16 : 3...10, squash: 0.85, dark: dark)
    }

    /// `count` specks round the layer's origin, `reach` out; `scale` grows
    /// them and their drift with the disc they belong to.
    fileprivate static func float(
        in dust: CALayer, reach: ClosedRange<CGFloat>, squash: CGFloat, dark: Bool,
        count: Int = Motion.Dust.count, scale: CGFloat = 1
    ) {
        for index in 0..<count {
            let angle = (CGFloat(index) + .random(in: 0...0.7)) / CGFloat(count) * 2 * .pi
            let radius = CGFloat.random(in: reach)
            let start = CGPoint(x: cos(angle) * radius, y: sin(angle) * radius * squash)
            let heading = CGFloat.random(in: 0...(2 * .pi))
            let drift = CGVector(dx: cos(heading) * Motion.Dust.drift * scale, dy: sin(heading) * Motion.Dust.drift * scale)
            let speck = CALayer()
            let side = CGFloat.random(in: Motion.Dust.size) * scale
            speck.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            speck.cornerRadius = side / 2
            speck.backgroundColor = .white
            speck.opacity = 0

            let path = CAKeyframeAnimation(keyPath: "position")
            path.values = [
                start,
                CGPoint(x: start.x + drift.dx / 2 - drift.dy / 3, y: start.y + drift.dy / 2 + drift.dx / 3),
                CGPoint(x: start.x + drift.dx, y: start.y + drift.dy),
            ].map { NSValue(point: $0) }
            path.calculationMode = .cubic
            let showing = CAKeyframeAnimation(keyPath: "opacity")
            let peak = dark ? Motion.Dust.darkOpacity : Motion.Dust.lightOpacity
            showing.values = [0, peak, peak, 0]
            showing.keyTimes = [0, 0.35, 0.65, 1]
            let float = CAAnimationGroup()
            float.animations = [path, showing]
            float.duration = Motion.Dust.period * .random(in: 0.8...1.2)
            float.timeOffset = float.duration * Double(index * 5 % count) / Double(count)
            float.repeatCount = .infinity
            float.isRemovedOnCompletion = false
            speck.add(float, forKey: "float")
            dust.addSublayer(speck)
        }
    }

    private var drawnTone = UpdateTone.normal
    private var hovered = false
    private var drawing = false
    /// Rounds of the arrow's drawing, for the tests.
    private(set) var rounds = 0
    private let arrow = NSImageView(frame: .zero)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        plate.alphaValue = 0
        wantsLayer = true
        // Over the plates, under the ring.
        dust.zPosition = 0.5
        layer?.addSublayer(dust)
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
        // The glyph with its blue shadow, both baked into the canvas; a bare
        // build shows the dev mark instead.
        arrow.image = Self.glyphs(UpdateStatus.tone).active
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
        // The specks are placed from the disc's centre.
        dust.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    /// Takes up the updater's word: there or not, at work or not.
    func follow() {
        let busy = UpdateStatus.busy
        arrow.alphaValue = busy ? 0 : 1
        ring.opacity = busy ? 1 : 0
        if busy, ring.animation(forKey: "turn") == nil {
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.byValue = -2 * Double.pi
            turn.duration = Motion.Time.turn
            turn.repeatCount = .infinity
            turn.isRemovedOnCompletion = false
            ring.add(turn, forKey: "turn")
        } else if !busy {
            ring.removeAnimation(forKey: "turn")
        }
        if drawnTone != UpdateStatus.tone { refreshPlates() }
        let wanted = UpdateStatus.available
        let changed = wanted != shown
        shown = wanted
        let animated = changed && window?.isVisible == true
        onShown?(wanted, animated)
        guard changed else { return }
        if wanted {
            isHidden = false
            refreshPlates()
        }
        let gone = { [weak self] in
            if let self, !self.shown {
                self.isHidden = true
                self.refreshPlates()
            }
        }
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
        fadePlate(to: 1, over: Motion.Time.fast)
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

    /// The plate's fade is a Core Animation one, from where it stands now.
    private func fadePlate(to value: Float, over seconds: Double) {
        plate.wantsLayer = true
        guard let layer = plate.layer else { plate.alphaValue = CGFloat(value); return }
        let from = layer.presentation()?.opacity ?? layer.opacity
        layer.removeAnimation(forKey: "plate")
        layer.opacity = value
        guard from != value, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = value
        fade.duration = seconds
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(fade, forKey: "plate")
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        fadePlate(to: 0, over: Motion.Time.normal)
    }

    /// Puts the plates and dots up for the theme and the window's focus.
    /// Main, not key: a popover or sheet takes the keys and the window
    /// stays the one at work, so the badge stays blue.
    func refreshPlates() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let active = window?.isMainWindow ?? true
        let tone = UpdateStatus.tone
        drawnTone = tone
        halo.image = Self.plate(halo: true, dark: dark, active: active, tone: tone)
        core.image = Self.plate(halo: false, dark: dark, active: active, tone: tone)
        let glyphs = Self.glyphs(tone)
        arrow.image = active ? glyphs.active : glyphs.idle
        refreshDust(dark: dark)
    }

    /// Focus comes and goes as a crossfade, not a jump.
    private func followFocus() {
        for view in [halo, core] {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = Motion.Time.fast
            view.layer?.add(fade, forKey: "focus")
        }
        refreshPlates()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers.forEach(NotificationCenter.default.removeObserver)
        keyObservers = []
        guard let window else { return }
        keyObservers = [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.followFocus() }
            }
        }
        refreshPlates()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshPlates()
    }
}

/// The update badge's disc, round and large, at the head of the update panel
/// (owner 2026-12-17): the same halo, core, arrow and specks.
final class UpdateDisc: NSView {
    /// The view; the disc is 60, the rest is room for the blur.
    static let side: CGFloat = 90
    private let halo = NSImageView()
    private let core = NSImageView()
    private let arrow = NSImageView()
    private let dust = CALayer()

    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        for view in [halo, core, arrow] {
            view.frame = bounds
            view.imageScaling = .scaleNone
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        dust.position = CGPoint(x: bounds.midX, y: bounds.midY)
        dust.zPosition = 0.5
        layer?.addSublayer(dust)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: Self.side, height: Self.side) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { draw() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        draw()
    }

    private func draw() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let side = Self.side
        func circle(_ width: CGFloat) -> CGRect {
            CGRect(x: (side - width) / 2, y: (side - width) / 2, width: width, height: width)
        }
        let tone = UpdateStatus.tone
        var back: NSImage!
        var front: NSImage!
        effectiveAppearance.performAsCurrentDrawingAppearance {
            back = UpdateBadgeHost.canvas(side) { _ in
                (dark ? tone.halo : tone.halo.withAlphaComponent(0.5)).setFill()
                NSBezierPath(ovalIn: circle(60)).fill()
            }
            front = UpdateBadgeHost.canvas(side) { _ in
                let rect = circle(50)
                NSBezierPath(ovalIn: rect).addClip()
                NSGradient(colors: [
                    tone.core[0].withAlphaComponent(0.8),
                    tone.core[1].withAlphaComponent(0.8),
                ])!.draw(
                    from: NSPoint(x: rect.midX, y: rect.maxY),
                    to: NSPoint(x: rect.midX, y: rect.maxY - rect.height * 0.3611),
                    options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation]
                )
            }
        }
        halo.image = UpdateBadgeHost.blurred(back, radius: 6)
        core.image = UpdateBadgeHost.blurred(front, radius: 3)
        // A dev build shows the dev mark instead of the arrow (owner
        // 2026-12-17), at the arrow's own point size.
        arrow.image = AppVersion.isDevBuild ? UpdateBadgeHost.devDiscGlyph(shadow: tone.halo) : UpdateBadgeHost.canvas(side) { context in
            let symbol = NSImage(systemSymbolName: tone.symbol, accessibilityDescription: nil)!
                .withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: 26, weight: .heavy)
                        .applying(NSImage.SymbolConfiguration(paletteColors: [.white])))!
            context.setShadow(offset: CGSize(width: 0, height: -4), blur: 12, color: tone.halo.cgColor)
            symbol.draw(in: CGRect(
                x: (side - symbol.size.width) / 2, y: (side - symbol.size.height) / 2,
                width: symbol.size.width, height: symbol.size.height
            ))
        }
        dust.sublayers = nil
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        UpdateBadgeHost.float(
            in: dust, reach: dark ? 30...40 : 8...27, squash: 1, dark: dark, count: 28, scale: 1.5)
    }
}
