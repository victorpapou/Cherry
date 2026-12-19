import Foundation
import YattUI
@preconcurrency import UserNotifications

/// Личные патчи юзера поверх общего приложения (owner 2026-12-19). Славик —
/// первый патч; компилируются они только в dev-сборку (флаг
/// `PATCHES_ENABLED`, ставит `make_app.sh` в dev-режиме), релизный бинарь
/// патченного кода не содержит вовсе.
///
/// Обновление по Sparkle заменяет бинарь на релизный — патчи исчезают
/// физически. Этот файл — часть непатченного кода: он переживает обновление
/// и по маркеру в UserDefaults (тоже переживает) узнаёт, что патчи были, а
/// текущая сборка без них, и предупреждает один раз на обновление.
enum Patches {
    /// Маркер «в этой инсталляции патчи были включены».
    static let enabledKey = "patches.enabled"
    /// Версия, собранная с патчами (для сведений).
    static let buildKey = "patches.build"

    /// Собрана ли текущая сборка с патчами.
    static var enabled: Bool {
        #if PATCHES_ENABLED
        return true
        #else
        return false
        #endif
    }

    /// Чистая логика проверки (owner 2026-12-19): предупреждать надо, когда
    /// маркер говорит «патчи были включены», а текущая сборка без патчей —
    /// то есть обновление их снесло. Без маркера юзер патчи и не ставил;
    /// с патчами в бинаре — предупреждать не о чем.
    static func postUpdateCheck(enabledMarker: Bool, buildHasPatches: Bool) -> Bool {
        enabledMarker && !buildHasPatches
    }

    /// Проверка на запуске: возвращает true один раз на каждое обновление,
    /// снесшее патчи (после предупреждения маркер снимается).
    static func checkAfterLaunch(defaults: UserDefaults = .standard) -> Bool {
        let warn = postUpdateCheck(
            enabledMarker: defaults.bool(forKey: enabledKey),
            buildHasPatches: enabled
        )
        if enabled {
            // Патченная сборка: маркер стоит всегда, пока патчи живы.
            defaults.set(true, forKey: enabledKey)
            defaults.set(AppVersion.display, forKey: buildKey)
        } else if warn {
            // Релиз без патчей: маркер снят — следующее обновление без
            // патчей предупредит снова.
            defaults.set(false, forKey: enabledKey)
        }
        return warn
    }

    /// Предупреждение «обновление снесло патчи»: системное уведомление,
    /// чтобы дошло даже без открытого окна (owner 2026-12-19).
    static func warnPatchesLost() {
        let title = L10n.Patches.lostTitle
        let body = L10n.Patches.lostBody
        // Not shown (refused or failed): the marker goes back, the next
        // launch tries again.
        let keep: @Sendable () -> Void = { UserDefaults.standard.set(true, forKey: enabledKey) }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return keep() }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let request = UNNotificationRequest(
                identifier: "patches.lost", content: content, trigger: nil
            )
            center.add(request) { error in
                if error != nil { keep() }
            }
        }
    }
}
