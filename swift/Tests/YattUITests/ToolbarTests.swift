import AppKit
import XCTest

@testable import YattApp
@testable import YattUI

/// The native toolbar (owner decision 2026-12-12: «да, nstoolbar»): the
/// system's unified bar holds «?» at the trailing edge of the main area and
/// the pane's own section after the system's inspector tracking separator.
/// The header stays in the board below the bar, while the search stands in
/// the window-wide footer (owner 2026-12-21).
@MainActor
final class ToolbarTests: XCTestCase {
    private func makeScene(collapsed: Bool, paneWidth: CGFloat = Layout.paneWidth) -> MainWindowFactory.Scene {
        let scene = MainWindowFactory.make(
            store: SharedBoardFixture.store,
            paneWidth: paneWidth,
            collapsed: collapsed,
            autosave: false
        )
        scene.window.setContentSize(NSSize(width: 1173, height: 715))
        scene.window.layoutIfNeeded()
        scene.window.layoutIfNeeded()
        return scene
    }

    func test_the_window_has_a_unified_toolbar() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        XCTAssertEqual(scene.window.toolbarStyle, .unified)
        XCTAssertEqual(toolbar.displayMode, .iconOnly)
    }

    func test_the_bar_keeps_search_and_the_header_out() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        let ids = toolbar.items.map(\.itemIdentifier.rawValue)
        // The header is the board's row and the search stands at its foot;
        // «?» belongs to the bar itself.
        XCTAssertFalse(ids.contains("cherry.header"))
        XCTAssertFalse(ids.contains("cherry.search"))
        let flex = try XCTUnwrap(
            ids.firstIndex(of: NSToolbarItem.Identifier.flexibleSpace.rawValue)
        )
        XCTAssertLessThan(flex, try XCTUnwrap(ids.firstIndex(of: "cherry.archive")))
    }

    func test_the_pane_section_follows_the_system_separator() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        let ids = toolbar.items.map(\.itemIdentifier.rawValue)
        let help = try XCTUnwrap(ids.firstIndex(of: "cherry.archive"))
        let separator = try XCTUnwrap(
            ids.firstIndex(of: "NSToolbarInspectorTrackingSeparatorItemIdentifier"),
            "the system's inspector tracking separator must be in the bar"
        )
        let toggle = try XCTUnwrap(ids.firstIndex(of: "cherry.paneToggle"))
        let close = try XCTUnwrap(ids.firstIndex(of: "cherry.paneClose"))
        // «?» (main area) → separator → toggle → close, the two together
        // at the window's corner (owner 2026-12-14).
        XCTAssertLessThan(help, separator)
        XCTAssertLessThan(separator, toggle)
        XCTAssertLessThan(toggle, close)
        // The pane's buttons keep the native 36 × 36 toolbar size inside
        // their padded hosts; only the glass itself is absent.
        let item = { (id: String) in toolbar.items.first { $0.itemIdentifier.rawValue == id } }
        for id in ["cherry.paneToggle", "cherry.paneClose"] {
            let host = try XCTUnwrap(item(id)?.view)
            let button = try XCTUnwrap(host.subviews.first)
            XCTAssertEqual(button.bounds.width, Layout.titlebarItemSize, accuracy: 2)
            XCTAssertEqual(button.bounds.height, Layout.titlebarItemSize, accuracy: 2)
        }
    }

    /// Owner correction 2026-12-21: the bare pane buttons keep the native
    /// size; what loses its inset is the hover fill. It covers the whole
    /// 36 pt round slot, exactly where the glass would be on a glass button.
    func test_the_pane_buttons_hover_fill_has_no_inset() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        for id in [BoardToolbarDelegate.paneToggleID, BoardToolbarDelegate.paneCloseID] {
            let host = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == id }?.view)
            let button = try XCTUnwrap(host.subviews.first)
            let shade = try XCTUnwrap(first(HoverShade.self, in: button))
            XCTAssertEqual(button.bounds.width, Layout.titlebarItemSize, accuracy: 0.5)
            XCTAssertEqual(shade.hoverCapsule.bounds.width, shade.bounds.width, accuracy: 0.5)
            XCTAssertEqual(shade.hoverCapsule.bounds.height, shade.bounds.height, accuracy: 0.5)
            XCTAssertEqual(shade.hoverCapsule.bounds.minX, 0, accuracy: 0.5)
            XCTAssertEqual(shade.hoverCapsule.bounds.minY, 0, accuracy: 0.5)
        }
    }

    /// Owner rule 2026-12-13: 8 pt (`Layout.toolbarSpacing`) from an end
    /// button to the window's or pane's edge and between unlike neighbours;
    /// the pane's own toggle/close pair is tighter, 6 pt (owner 2026-12-22).
    func test_the_right_toolbar_keeps_the_eight_point_rhythm() throws {
        // Narrow panes are the regression case: when the folded title takes
        // too much reserved width, the system's tracking bar stops trailing
        // the buttons and their right margin grows (owner screenshot 2026-12-22).
        for paneWidth in [Layout.paneMinWidth, CGFloat(354.5), Layout.paneWidth] {
            let scene = makeScene(collapsed: false, paneWidth: paneWidth)
            let toolbar = try XCTUnwrap(scene.window.toolbar)
            let content = try XCTUnwrap(scene.window.contentView)

            func capsule(_ id: String) throws -> NSView {
                let host = try XCTUnwrap(
                    toolbar.items.first { $0.itemIdentifier.rawValue == id }?.view
                )
                return try XCTUnwrap(host.subviews.first)
            }
            func frame(_ view: NSView) -> NSRect {
                view.convert(view.bounds, to: content)
            }

            let help = try capsule("cherry.archive")
            let toggle = try capsule("cherry.paneToggle")
            let close = try capsule("cherry.paneClose")
            // The tracking separator stands at the divider — with the floating
            // inspector the pane is the second subview's leading edge.
            let divider = scene.split.splitView.arrangedSubviews[1].frame.minX
            let width = content.bounds.width
            let eight = Layout.toolbarSpacing

            // button ↔ button, button ↔ separator, end button ↔ window edge.
            XCTAssertEqual(abs(frame(help).maxX - divider), eight, accuracy: 1)
            // «В отдельном окне» stands beside the close at their own
            // tighter gap (owner 2026-12-22); the outer edge keeps 8.
            XCTAssertEqual(
                frame(close).minX - frame(toggle).maxX,
                Layout.buttonGap,
                accuracy: 0.5
            )
            XCTAssertEqual(abs(width - frame(close).maxX), eight, accuracy: 0.5)
            // One native size for every capsule: 36 pt in the 52 pt strip — 8 pt
            // above and below on the bar's own centring.
            for view in [help, toggle, close] {
                XCTAssertEqual(view.bounds.height, Layout.titlebarItemSize, accuracy: 0.5)
            }
        }
    }

    /// Fullscreen carries the same pair by hand, outside the toolbar: its
    /// gap stays 6 while the close keeps 8 to the window's edge.
    func test_fullscreen_pane_buttons_keep_their_six_point_gap() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        let content = try XCTUnwrap(scene.window.contentView)
        let head = try XCTUnwrap(content.superview)
        func capsule(_ id: String) throws -> NSView {
            let host = try XCTUnwrap(
                toolbar.items.first { $0.itemIdentifier.rawValue == id }?.view
            )
            return try XCTUnwrap(host.subviews.first)
        }
        let toggle = try capsule("cherry.paneToggle")
        let close = try capsule("cherry.paneClose")
        let chrome = try XCTUnwrap(scene.window.delegate as? FullScreenChrome)
        chrome.set(full: true)
        scene.window.layoutIfNeeded()
        head.layoutSubtreeIfNeeded()
        defer { chrome.set(full: false) }

        let toggleFrame = toggle.convert(toggle.bounds, to: head)
        let closeFrame = close.convert(close.bounds, to: head)
        XCTAssertEqual(
            closeFrame.minX - toggleFrame.maxX,
            Layout.buttonGap,
            accuracy: 0.5
        )
        XCTAssertEqual(
            head.bounds.width - closeFrame.maxX,
            Layout.toolbarSpacing,
            accuracy: 0.5
        )
    }

    /// Owner 2026-12-21: once the page title folds away, the sidebar's bar
    /// shows the small board-sized box with the task's name beside it.
    func test_scrolling_the_pane_folds_its_title_into_the_toolbar() throws {
        SharedBoardFixture.clearBoard()
        SharedBoardFixture.create("Почитать реддит", in: .inProgress)
        let store = SharedBoardFixture.store
        let root = store.snapshot(.inProgress)[0]
        for index in 1...24 {
            try store.dispatch([.create(
                column: .inProgress, after: nil, parent: root.id, title: "Подзадача \(index)"
            )])
        }
        let scene = makeScene(collapsed: false)
        scene.window.orderBack(nil)
        scene.pane.show(taskId: root.taskId, column: .inProgress, store: store)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        scene.window.layoutIfNeeded()
        let pane = try XCTUnwrap(first(DetailPaneView.self, in: scene.pane.view))
        pane.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 90))
        pane.scrollView.reflectScrolledClipView(pane.scrollView.contentView)
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: pane.scrollView.contentView)
        pane.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        scene.window.layoutIfNeeded()

        let toolbar = try XCTUnwrap(scene.window.toolbar)
        let host = try XCTUnwrap(
            toolbar.items.first { $0.itemIdentifier == BoardToolbarDelegate.paneCheckID }?.view
        )
        let header = try XCTUnwrap(host.subviews.first as? FoldedTaskHeader)
        XCTAssertEqual(header.title.stringValue, "Почитать реддит")
        XCTAssertGreaterThan(header.fold.alphaValue, 0.9)
        XCTAssertLessThan(header.place.alphaValue, 0.1)
        XCTAssertEqual(header.bounds.width, FoldedTaskHeader.width, accuracy: 0.5)
        XCTAssertEqual(header.check.frame.width, FoldedTaskHeader.checkSide, accuracy: 0.5)
        let titleRect = header.title.convert(
            header.title.alignmentRect(forFrame: header.title.bounds), to: header
        )
        XCTAssertEqual(titleRect.minX, header.check.frame.maxX, accuracy: 0.5)
        // The box in the bar stands on the signs' own axis (owner 2026-12-23).
        let box = header.check.convert(header.check.bounds, to: nil)
        XCTAssertEqual(
            box.midX - pane.convert(pane.bounds, to: nil).minX,
            pane.sideInset + Layout.checkboxSize / 2, accuracy: 0.5
        )
        let sign = header.place.icon.convert(header.place.icon.bounds, to: nil)
        XCTAssertEqual(sign.midX, box.midX, accuracy: 0.5)
    }

    func test_the_pane_section_is_taken_off_when_the_pane_shuts() throws {
        // A launch with a shut pane has the base strip only; opening the
        // pane inserts its section (v1: «Hidden while it is shut»).
        let scene = makeScene(collapsed: true)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        var ids = toolbar.items.map(\.itemIdentifier.rawValue)
        XCTAssertFalse(ids.contains("cherry.paneToggle"))
        XCTAssertFalse(ids.contains("cherry.paneClose"))
        XCTAssertFalse(ids.contains("NSToolbarInspectorTrackingSeparatorItemIdentifier"))

        scene.split.toggleInspector(nil)
        _ = RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        ids = toolbar.items.map(\.itemIdentifier.rawValue)
        XCTAssertTrue(ids.contains("cherry.paneToggle"))
        XCTAssertTrue(ids.contains("NSToolbarInspectorTrackingSeparatorItemIdentifier"))
    }

    /// The footer belongs to the window, not to the board's split item:
    /// opening the inspector leaves the timer exactly where
    /// it was (owner 2026-12-21).
    func test_the_footer_is_window_wide_and_does_not_follow_the_inspector() throws {
        func frames(collapsed: Bool) throws -> (timer: NSRect, edge: CGFloat) {
            let scene = makeScene(collapsed: collapsed)
            scene.window.layoutIfNeeded()
            let footer = scene.board.footer
            footer.layoutSubtreeIfNeeded()
            let content = try XCTUnwrap(scene.window.contentView)
            return (
                footer.timerBar.convert(footer.timerBar.bounds, to: nil),
                content.convert(content.bounds, to: nil).maxX
            )
        }
        let shut = try frames(collapsed: true)
        let open = try frames(collapsed: false)
        XCTAssertEqual(shut.timer.maxX, open.timer.maxX, accuracy: 0.5)
        XCTAssertEqual(shut.edge - shut.timer.maxX, Layout.toolbarSpacing, accuracy: 0.5)
    }

    /// «?» follows the footer buttons' own pattern without leaving the bar:
    /// a 36 pt interactive glass circle in a 36 pt toolbar capsule (owner
    /// 2026-12-21).
    func test_help_is_a_toolbar_glass_button() throws {
        let scene = makeScene(collapsed: false)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        let host = try XCTUnwrap(
            toolbar.items.first { $0.itemIdentifier == BoardToolbarDelegate.archiveID }?.view
        )
        let button = try XCTUnwrap(host.subviews.first as? GlassButton)
        XCTAssertEqual(button.bounds.width, Layout.titlebarItemSize, accuracy: 0.5)
        XCTAssertEqual(button.bounds.height, Layout.titlebarItemSize, accuracy: 0.5)
        XCTAssertTrue(button.subviews.contains { $0 is NSGlassEffectView })
    }

    /// The press feedback itself: the event reaches the button inside the
    /// glass's content view, and the glass's presentation layer swells. A
    /// transparent cover breaks the first half of that chain; a nested
    /// NSButton tracking loop steals the sideways drags from the glass's flex
    /// recognizer (owner 2026-12-21: «?» grew, but did not stretch).
    func test_help_glass_stretches_under_press() throws {
        let scene = makeScene(collapsed: false)
        let window = scene.window
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        window.layoutIfNeeded()
        let toolbar = try XCTUnwrap(window.toolbar)
        let host = try XCTUnwrap(
            toolbar.items.first { $0.itemIdentifier == BoardToolbarDelegate.archiveID }?.view
        )
        let button = try XCTUnwrap(host.subviews.first as? GlassButton)
        let glass = try XCTUnwrap(button.subviews.first { $0 is NSGlassEffectView })
        let point = button.convert(
            NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil
        )
        let root = try XCTUnwrap(window.contentView?.superview)
        let hit = try XCTUnwrap(root.hitTest(point))
        XCTAssertTrue(
            String(describing: type(of: hit)).contains("PressCover"),
            "the press must land inside the glass, got \(type(of: hit))"
        )
        func event(_ type: NSEvent.EventType, at location: NSPoint, pressure: Double) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: Float(pressure)
            ))
        }
        func scale(of layer: CALayer) -> CGFloat {
            var best = layer.transform.m11
            for sublayer in layer.sublayers ?? [] {
                best = max(best, scale(of: sublayer))
            }
            return best
        }

        // The cover must stream the press: mouseDown returns at once, so the
        // glass's flex recognizer receives every sideways drag through the
        // normal event stream. If it ever enters NSButton's nested tracking
        // loop again, this timer is what lets that loop finish — and the
        // elapsed-time assertion below fails instead of hanging the suite.
        let windowNumber = window.windowNumber
        let releaseTimer = Timer(timeInterval: 0.4, repeats: false) { _ in
            MainActor.assumeIsolated {
                if let up = NSEvent.mouseEvent(
                    with: .leftMouseUp,
                    location: NSPoint(x: point.x - 100, y: point.y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 0
                ) {
                    NSApp.postEvent(up, atStart: false)
                }
            }
        }
        RunLoop.main.add(releaseTimer, forMode: .default)
        RunLoop.main.add(releaseTimer, forMode: .eventTracking)
        let started = Date()
        NSApp.sendEvent(try event(.leftMouseDown, at: point, pressure: 1))
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.2)
        releaseTimer.invalidate()

        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        let presentation = try XCTUnwrap(glass.layer?.presentation())
        XCTAssertGreaterThan(scale(of: presentation), 1.02)
        // Up outside: the press ends without opening the sheet.
        NSApp.sendEvent(try event(
            .leftMouseUp, at: NSPoint(x: point.x - 100, y: point.y), pressure: 0
        ))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    }

    /// The overlay positions the footer controls but must not swallow clicks
    /// meant for the board or the inspector underneath.
    func test_the_footer_overlay_falls_through_where_it_is_empty() throws {
        let scene = makeScene(collapsed: false)
        scene.window.layoutIfNeeded()
        let footer = scene.board.footer
        footer.layoutSubtreeIfNeeded()
        XCTAssertNil(footer.hitTest(NSPoint(x: footer.bounds.midX, y: footer.bounds.midY)))
    }

    private func first<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let found = view as? T { return found }
        for subview in view.subviews {
            if let found = first(type, in: subview) { return found }
        }
        return nil
    }
}
