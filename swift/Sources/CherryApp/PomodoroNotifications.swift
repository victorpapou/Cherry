import AppKit
import UserNotifications
import YattFFIBindings
import CherryUI

/// Phase 4c: the «Помидор готов» / «Перерыв закончился» notifications with
/// action buttons. The texts are v1's, verbatim. The permission is
/// requested when the first timer run starts. Notifications go out without
/// a sound; the Glass sound plays through `NSSound` at the phase end,
/// regardless of the notification permission (owner fix 2026-12-12).
@MainActor
final class PomodoroNotifications: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let workDoneCategory = "WORK_DONE"
    static let breakDoneCategory = "BREAK_DONE"
    private static let startBreakAction = "START_BREAK"
    private static let skipAction = "SKIP"
    private static let startWorkAction = "START_WORK"

    /// «Начать перерыв» / «Начать работу» with the phase to start.
    var onStartPhase: (@MainActor (Phase) -> Void)?
    var onSkip: (@MainActor () -> Void)?
    var onOpenWindow: (@MainActor () -> Void)?

    /// The phase the current notification's start button leads to (the
    /// `next` of the finished one).
    private var pendingStartPhase: Phase?

    /// macOS shows nothing from Cherry: refused, or the alert style is
    /// «None». Told once per launch, at a timer start.
    var onBlocked: (@MainActor () -> Void)?

    private var authorizationRequested = false
    private var warned = false

    /// Called while a timer runs. The first run asks for the permission; a
    /// missed or refused prompt used to leave the app silent for good.
    @MainActor
    func requestAuthorizationIfNeeded() {
        guard !warned else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            let alerts = settings.alertSetting
            Task { @MainActor [weak self] in
                guard let self else { return }
                if status == .notDetermined {
                    self.request()
                } else if Self.blocked(status, alerts: alerts) {
                    self.warn()
                }
            }
        }
    }

    nonisolated static func blocked(_ status: UNAuthorizationStatus, alerts: UNNotificationSetting) -> Bool {
        status == .denied || (status == .authorized && alerts == .disabled)
    }

    private func request() {
        guard !authorizationRequested else { return }
        authorizationRequested = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) {
            granted, error in
            guard !granted else { return }
            NSLog("Cherry notifications refused: %@", String(describing: error))
            Task { @MainActor [weak self] in self?.warn() }
        }
    }

    private func warn() {
        guard !warned else { return }
        warned = true
        onBlocked?()
    }

    /// Cherry's page in the system's notification settings.
    static func openSystemSettings() {
        let page = "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.viktor.cherry"
        if let url = URL(string: page) { NSWorkspace.shared.open(url) }
    }

    /// Registers the two action sets: after work — «Начать перерыв» and
    /// «Пропустить», after a break — «Начать работу» (owner phase 4c).
    /// Also takes the delegate: without it the system shows nothing while
    /// the app is frontmost and the buttons answer to nobody.
    @MainActor
    func registerCategories() {
        UNUserNotificationCenter.current().delegate = self
        // For the logs when «nothing arrives»: what the system allows.
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            NSLog(
                "Cherry notifications: authorization %ld, alerts %ld",
                settings.authorizationStatus.rawValue, settings.alertSetting.rawValue
            )
        }
        let startBreak = UNNotificationAction(
            identifier: Self.startBreakAction,
            title: L10n.Notif.startBreak,
            options: []
        )
        let skip = UNNotificationAction(
            identifier: Self.skipAction,
            title: L10n.Common.skip,
            options: []
        )
        let startWork = UNNotificationAction(
            identifier: Self.startWorkAction,
            title: L10n.Notif.startWork,
            options: []
        )
        let workDone = UNNotificationCategory(
            identifier: Self.workDoneCategory,
            actions: [startBreak, skip],
            intentIdentifiers: [],
            options: []
        )
        let breakDone = UNNotificationCategory(
            identifier: Self.breakDoneCategory,
            actions: [startWork],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([workDone, breakDone])
    }

    /// The settings' «Звук в конце фазы», on unless turned off.
    static let soundKey = "cherry.phaseSound"
    static var playsSound: Bool { UserDefaults.standard.object(forKey: soundKey) as? Bool ?? true }

    /// Which of the system's sounds, Glass unless picked.
    static let soundNameKey = "cherry.phaseSoundName"
    static var soundName: String { UserDefaults.standard.string(forKey: soundNameKey) ?? "Glass" }
    static let sounds = [
        "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse",
        "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink",
    ]

    /// The v1 texts (`yatt_app::app.rs`), verbatim. The sound plays
    /// here, whatever the notification permission is (owner fix).
    @MainActor
    func phaseFinished(phase: Phase, next: Phase) {
        pendingStartPhase = next
        if Self.playsSound { NSSound(named: Self.soundName)?.play() }
        let title: String
        let body: String
        let category: String
        switch (phase, next) {
        case (.work, .longBreak):
            title = L10n.Notif.pomodoroDone
            body = L10n.Notif.longBreak
            category = Self.workDoneCategory
        case (.work, _):
            title = L10n.Notif.pomodoroDone
            body = L10n.Notif.breakTime
            category = Self.workDoneCategory
        case (_, .work):
            title = L10n.Notif.breakOver
            body = L10n.Notif.workTime
            category = Self.breakDoneCategory
        default:
            title = L10n.Notif.phaseOver
            body = L10n.Notif.phaseNext
            category = Self.workDoneCategory
        }
        post(title: title, body: body, category: category)
    }

    @MainActor
    private func post(title: String, body: String, category: String) {
        // No permission check here: the system drops what is not allowed, and
        // a stored answer went stale when the switch was flipped in Settings.
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category
        // No notification sound: the app plays its own (owner fix).
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: UNUserNotificationCenterDelegate (called off the main thread)

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        // The delegate calls back immediately, so the completion may fire
        // before the main-thread work.
        completionHandler()
        let action = response.actionIdentifier
        Task { @MainActor [weak self] in
            switch action {
            case Self.startBreakAction, Self.startWorkAction:
                // The button leads to the phase the notification announced;
                // never pauses (owner fix: start only).
                if let target = self?.pendingStartPhase {
                    self?.onStartPhase?(target)
                }
            case Self.skipAction:
                self?.onSkip?()
            default:
                // A tap on the notification body opens the window (owner 4c).
                self?.onOpenWindow?()
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didOpen notification: UNNotification
    ) {
        Task { @MainActor [weak self] in
            self?.onOpenWindow?()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Show the banner even when the app is frontmost, as v1 did.
        completionHandler([.banner, .list, .sound])
    }
}
