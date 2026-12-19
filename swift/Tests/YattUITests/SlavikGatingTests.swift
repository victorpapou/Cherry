#if PATCHES_ENABLED
import AppKit
import XCTest
import YattUI

@testable import YattApp

/// Славик — личный плагин-модификация юзера (owner 2026-12-19): в релизной
/// сборке у обычного юзера не существует ни кнопки, ни тулбар-айтема, ни
/// живого моста. Режим сборки форсируется хуком `AppVersion
/// .isDevBuildOverride`; каждый тест сбрасывает его в tearDown — утечка
/// форса в соседний тест недопустима.
@MainActor
final class SlavikGatingTests: XCTestCase {

    override func tearDown() {
        AppVersion.isDevBuildOverride = nil
        SlavikBridge.dialOverride = nil
        super.tearDown()
    }

    // MARK: Релиз: у юзера нет ничего славикового

    func test_release_factory_creates_no_button() {
        AppVersion.isDevBuildOverride = false
        XCTAssertNil(SlavikToolbarButton.make())
    }

    func test_release_bridge_ignores_clicks() {
        AppVersion.isDevBuildOverride = false
        let bridge = SlavikBridge()
        let before = bridge.lastSync?.count
        bridge.check()
        // Мост мёртв: состояние не сдвинулось, ничего не подключалось.
        XCTAssertEqual(bridge.state, .idle)
        XCTAssertEqual(bridge.lastSync?.count, before)
    }

    func test_release_bridge_never_fires_state_changed() {
        AppVersion.isDevBuildOverride = false
        let bridge = SlavikBridge()
        var fired = false
        let token = NotificationCenter.default.addObserver(
            forName: SlavikBridge.stateChanged, object: nil, queue: .main
        ) { _ in fired = true }
        defer { NotificationCenter.default.removeObserver(token) }
        bridge.check()
        XCTAssertFalse(fired)
    }

    func test_release_toolbar_keeps_help_and_has_no_slavik() {
        AppVersion.isDevBuildOverride = false
        let help = GlassButton(frame: .zero, glyphs: [], style: .glass)
        let delegate = BoardToolbarDelegate(
            searchHost: NSView(),
            help: help,
            slavik: nil,
            paneToggle: NSView(),
            paneClose: GlassButton(frame: .zero, glyphs: [], style: .glass)
        )
        let toolbar = NSToolbar(identifier: "test")
        let ids = delegate.toolbarDefaultItemIdentifiers(toolbar)
        let slavikID = NSToolbarItem.Identifier("yatt.slavik")
        let helpID = NSToolbarItem.Identifier("yatt.help")
        XCTAssertTrue(ids.contains(helpID), "релиз держит «?»")
        XCTAssertFalse(ids.contains(slavikID), "у юзера нет кнопки Славика")
        XCTAssertNil(
            delegate.toolbar(toolbar, itemForItemIdentifier: slavikID, willBeInsertedIntoToolbar: true),
            "айтем Славика не выдаётся системе, даже если её кто-то спросит"
        )
    }

    func test_release_allowed_identifiers_have_no_slavik() {
        AppVersion.isDevBuildOverride = false
        let help = GlassButton(frame: .zero, glyphs: [], style: .glass)
        let delegate = BoardToolbarDelegate(
            searchHost: NSView(),
            help: help,
            slavik: nil,
            paneToggle: NSView(),
            paneClose: GlassButton(frame: .zero, glyphs: [], style: .glass)
        )
        let toolbar = NSToolbar(identifier: "test")
        XCTAssertFalse(
            delegate.toolbarAllowedItemIdentifiers(toolbar)
                .contains(NSToolbarItem.Identifier("yatt.slavik"))
        )
    }

    // MARK: Dev build: кнопка существует и стоит вместо «?»

    func test_dev_factory_creates_button() {
        AppVersion.isDevBuildOverride = true
        XCTAssertNotNil(SlavikToolbarButton.make())
    }

    func test_dev_toolbar_has_slavik_instead_of_help() {
        AppVersion.isDevBuildOverride = true
        let slavik = SlavikToolbarButton.make()
        let delegate = BoardToolbarDelegate(
            searchHost: NSView(),
            help: nil,
            slavik: slavik?.host,
            paneToggle: NSView(),
            paneClose: GlassButton(frame: .zero, glyphs: [], style: .glass)
        )
        let toolbar = NSToolbar(identifier: "test")
        let ids = delegate.toolbarDefaultItemIdentifiers(toolbar)
        let slavikID = NSToolbarItem.Identifier("yatt.slavik")
        XCTAssertTrue(ids.contains(slavikID))
        XCTAssertFalse(ids.contains(NSToolbarItem.Identifier("yatt.help")), "в dev сборке «?» нет")
        XCTAssertNotNil(
            delegate.toolbar(toolbar, itemForItemIdentifier: slavikID, willBeInsertedIntoToolbar: true)
        )
    }

    func test_override_hook_drives_is_dev_build() {
        // Санити крюка: форс действительно управляет режимом сборки —
        // в обе стороны, независимо от окружения раннера.
        AppVersion.isDevBuildOverride = true
        XCTAssertTrue(AppVersion.isDevBuild)
        AppVersion.isDevBuildOverride = false
        XCTAssertFalse(AppVersion.isDevBuild)
    }

    // MARK: Поведение моста в dev не зависит от ключей юзера

    func test_bridge_starts_from_idle_and_syncing_suppresses_double_click() {
        AppVersion.isDevBuildOverride = true
        SlavikBridge.dialOverride = {} // без сети
        let bridge = SlavikBridge()
        bridge.check()
        XCTAssertEqual(bridge.state, .syncing)
        // Повторный клик в синке ничего не ломает: состояние то же.
        bridge.check()
        XCTAssertEqual(bridge.state, .syncing)
    }

    func test_bridge_recovers_to_done_after_cycle() {
        AppVersion.isDevBuildOverride = true
        SlavikBridge.dialOverride = {}
        let bridge = SlavikBridge()
        // finish(.done) пишет lastSync в UserDefaults — сохраняем и
        // возвращаем честные значения юзера.
        let d = UserDefaults.standard.object(forKey: "slavik.lastSync.date")
        let c = UserDefaults.standard.object(forKey: "slavik.lastSync.count")
        defer {
            if let d { UserDefaults.standard.set(d, forKey: "slavik.lastSync.date") } else { UserDefaults.standard.removeObject(forKey: "slavik.lastSync.date") }
            if let c { UserDefaults.standard.set(c, forKey: "slavik.lastSync.count") } else { UserDefaults.standard.removeObject(forKey: "slavik.lastSync.count") }
        }
        bridge.check()
        XCTAssertEqual(bridge.state, .syncing)
        bridge.finishForTests(.done)
        XCTAssertEqual(bridge.state, .done)
        XCTAssertNotNil(bridge.lastSync)
        // Повторный клик после готового синка снова начинает цикл.
        bridge.check()
        XCTAssertEqual(bridge.state, .syncing)
    }

    // MARK: Строка поповера

    func test_popover_line_without_sync() {
        XCTAssertNil(SlavikToolbarButton.lastSyncLine(nil).range(of: "Синк"))
        XCTAssertEqual(SlavikToolbarButton.lastSyncLine(nil), "Ещё не синкалось")
    }

    func test_popover_line_empty_queue_says_pusto() {
        let line = SlavikToolbarButton.lastSyncLine(.init(date: Date(), count: 0))
        XCTAssertTrue(line.contains("пусто"), line)
        XCTAssertFalse(line.contains("0 задач"), line)
    }

    func test_popover_line_pluralization() {
        func tail(_ n: Int) -> String {
            let line = SlavikToolbarButton.lastSyncLine(.init(date: Date(), count: n))
            guard let range = line.range(of: "· ") else { return "" }
            return String(line[range.upperBound...])
        }
        XCTAssertEqual(tail(1), "1 задачу")
        XCTAssertEqual(tail(2), "2 задачи")
        XCTAssertEqual(tail(4), "4 задачи")
        XCTAssertEqual(tail(5), "5 задач")
        XCTAssertEqual(tail(11), "11 задач")
        XCTAssertEqual(tail(12), "12 задач")
        XCTAssertEqual(tail(21), "21 задачу")
        XCTAssertEqual(tail(22), "22 задачи")
        XCTAssertEqual(tail(25), "25 задач")
        XCTAssertEqual(tail(101), "101 задачу")
        XCTAssertEqual(tail(111), "111 задач")
        XCTAssertEqual(tail(112), "112 задач")
    }
}

#endif
