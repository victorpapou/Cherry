import XCTest

@testable import YattApp

/// Проверка после обновления (owner 2026-12-19): обновление заменяет бинарь
/// на релизный, патчи (Славик и будущие) исчезают физически; маркер в
/// UserDefaults переживает обновление — по нему узнаём и предупреждаем один
/// раз. Логика чистая, живёт в непатченном коде.
final class PatchesTests: XCTestCase {
    func test_no_marker_means_no_warning() {
        // Юзер патчи и не ставил — обновление ничего не снесло.
        XCTAssertFalse(Patches.postUpdateCheck(enabledMarker: false, buildHasPatches: false))
    }

    func test_patched_build_never_warns() {
        // Патчи в бинаре живы — предупреждать не о чем.
        XCTAssertFalse(Patches.postUpdateCheck(enabledMarker: false, buildHasPatches: true))
        XCTAssertFalse(Patches.postUpdateCheck(enabledMarker: true, buildHasPatches: true))
    }

    func test_marker_without_patches_warns_once() {
        // Были включены — обновление снесло: единственный сценарий
        // предупреждения.
        XCTAssertTrue(Patches.postUpdateCheck(enabledMarker: true, buildHasPatches: false))
    }

    func test_check_after_launch_persists_marker_in_patched_build() {
        let defaults = UserDefaults(suiteName: "patches.test")!
        defaults.removePersistentDomain(forName: "patches.test")
        // Патченный бинарь ставит маркер, сколько ни запускай.
        #if PATCHES_ENABLED
        XCTAssertFalse(Patches.checkAfterLaunch(defaults: defaults))
        XCTAssertTrue(defaults.bool(forKey: Patches.enabledKey))
        XCTAssertFalse(Patches.postUpdateCheck(
            enabledMarker: defaults.bool(forKey: Patches.enabledKey),
            buildHasPatches: Patches.enabled
        ))
        #else
        // Непатченный бинарь без маркера молчит.
        XCTAssertFalse(Patches.checkAfterLaunch(defaults: defaults))
        XCTAssertFalse(defaults.bool(forKey: Patches.enabledKey))
        #endif
    }

    func test_check_after_launch_clears_marker_and_warns_once() {
        let defaults = UserDefaults(suiteName: "patches.test2")!
        defaults.removePersistentDomain(forName: "patches.test2")
        defaults.set(true, forKey: Patches.enabledKey)
        // Предупреждаем один раз: маркер снят, повторный запуск молчит —
        // пока патченная сборка снова не поставит маркер.
        let expectWarn = !Patches.enabled
        XCTAssertEqual(Patches.checkAfterLaunch(defaults: defaults), expectWarn)
        XCTAssertEqual(Patches.checkAfterLaunch(defaults: defaults), false)
    }
}
