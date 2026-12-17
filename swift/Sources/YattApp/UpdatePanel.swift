import AppKit
import Sparkle
import SwiftUI
import YattUI

/// The version the running bundle carries: for the settings window and the
/// update panel. A bare executable (`swift run`, tests) has no bundle of its
/// own and says «dev».
enum AppVersion {
    static var short: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    static var isBundled: Bool {
        short != "dev"
    }

    /// A dev build (owner 2026-12-17): a bare executable, or a bundle made by
    /// `make_app.sh` without an explicit `YATT_VERSION` — it carries the last
    /// released version and shows the dev mark instead of the update arrow,
    /// so a local build never poses as a shipped one.
    static var isDevBuild: Bool {
        !isBundled || Bundle.main.object(forInfoDictionaryKey: "YATTDevBuild") as? Bool == true
    }

    /// «0.2.6» — the plain version for the settings row; a bare executable
    /// has no version and says «DEV» (owner 2026-12-17).
    static var display: String {
        isBundled ? short : "DEV"
    }

    /// The chip that follows the version in the settings row (owner
    /// 2026-12-17, variant б): «DEV» over a dev build, nil otherwise — the
    /// build number stays in the bundle for Sparkle, out of the UI.
    static var devBadge: String? {
        isBundled && isDevBuild ? "DEV" : nil
    }
}


/// What the badge by the traffic lights shows: it stands there only while a
/// newer version is known, and turns a ring while the updater is at work.
@MainActor
enum UpdateStatus {
    static let changed = Notification.Name("yatt.updateStatus")
    static var available = false {
        didSet { if oldValue != available { NotificationCenter.default.post(name: changed, object: nil) } }
    }
    static var busy = false {
        didSet { if oldValue != busy { NotificationCenter.default.post(name: changed, object: nil) } }
    }
}

/// What the update panel shows now. The driver moves it from checking to a
/// found update, through the download, to the install; the form only reads it.
@MainActor
final class UpdatePanelModel: ObservableObject {
    enum Phase: Equatable {
        case checking
        /// A new version is offered; the string is its short version.
        case found(String)
        /// `nil` while the size is unknown.
        case downloading(Double?)
        case extracting(Double?)
        case ready(String)
        case installing
        case upToDate
        case failed(String)
    }

    @Published var phase: Phase = .checking {
        didSet {
            switch phase {
            case .checking, .downloading, .extracting, .installing: UpdateStatus.busy = true
            case .found, .ready, .upToDate, .failed: UpdateStatus.busy = false
            }
        }
    }
    /// The capsules under the text. `nil` hides one.
    @Published var primaryTitle: String?
    @Published var secondaryTitle: String?
    var primaryAction: () -> Void = {}
    var secondaryAction: () -> Void = {}

    func set(_ phase: Phase, primary: String?, secondary: String?) {
        self.phase = phase
        primaryTitle = primary
        secondaryTitle = secondary
    }

    var heading: String {
        switch phase {
        case .checking: "Проверяем обновления…"
        case .found: "Доступно обновление"
        case .downloading: "Скачиваем обновление…"
        case .extracting: "Распаковываем обновление…"
        case .ready: "Готово к установке"
        case .installing: "Устанавливаем обновление…"
        case .upToDate: "У вас последняя версия"
        case .failed: "Не удалось обновить"
        }
    }

    var detail: String {
        switch phase {
        case .checking:
            "Yatt \(AppVersion.short) ищет новую версию на GitHub."
        case .found(let version):
            "Yatt \(version) — у вас \(AppVersion.short)."
        case .downloading:
            "Новая версия скачивается."
        case .extracting:
            "Новая версия готовится к установке."
        case .ready(let version):
            "Yatt \(version) установится и перезапустится."
        case .installing:
            "Приложение закроется и откроется уже новым."
        case .upToDate:
            "Yatt \(AppVersion.short) — самая новая версия."
        case .failed(let message):
            message
        }
    }
}

/// The settings' version row (owner 2026-12-17, variant б): the version, then
/// a small «DEV» chip over a dev build — fill only, no border (owner
/// 2026-12-17).
struct VersionBadge: View {
    var body: some View {
        HStack(spacing: 6) {
            Text(AppVersion.display)
            if let badge = AppVersion.devBadge {
                Text(badge)
                    .font(.caption)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.primary.opacity(0.045)))
            }
        }
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }
}

/// The update window: the space sheet's form one to one (owner 2026-12-14) —
/// a 60 pt sign over a centred heading and text, capsules across the foot.
/// Sparkle's own driver draws a system alert; this one is drawn by the app,
/// over its dimmed window.
private struct UpdateDiscView: NSViewRepresentable {
    func makeNSView(context: Context) -> UpdateDisc { UpdateDisc(frame: .zero) }
    func updateNSView(_ view: UpdateDisc, context: Context) {}
}

struct UpdateForm: View {
    @ObservedObject var model: UpdatePanelModel

    var body: some View {
        VStack(spacing: 14) {
            UpdateDiscView()
                .frame(width: UpdateDisc.side, height: UpdateDisc.side)
                // Laid out as the 60 pt disc; the blur spills past it.
                .frame(width: 60, height: 60)
            Text(model.heading)
                .font(.system(size: 15, weight: .semibold))
                .multilineTextAlignment(.center)
            Text(model.detail)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                // The plate is sized once: every state takes the same room.
                .frame(height: 50, alignment: .top)
            // Its room stays when a state has no bar.
            ZStack {
                Color.clear
                progress
            }
            .frame(height: 16)
            buttons.frame(height: 32)
        }
        .padding(18)
        .frame(width: 280)
        .tint(Color(nsColor: Palette.accent))
    }

    @ViewBuilder private var progress: some View {
        switch model.phase {
        case .downloading(let fraction), .extracting(let fraction):
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1))
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
        case .checking, .installing:
            ProgressView()
                .controlSize(.small)
        case .found, .ready, .upToDate, .failed:
            EmptyView()
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if let title = model.secondaryTitle {
                button(title, action: model.secondaryAction)
                    .keyboardShortcut(.cancelAction)
            }
            if let title = model.primaryTitle {
                button(title, action: model.primaryAction)
                    .keyboardShortcut(.defaultAction)
            }
        }
        // A lone button answers ⎋ as well as ⏎.
        .background {
            if model.secondaryTitle == nil, model.primaryTitle != nil {
                Button("", action: model.primaryAction)
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).lineLimit(1) }
            .buttonStyle(SheetCapsule(ink: .primary))
    }
}

/// Sparkle's user driver, answered by the app's own panel instead of the
/// system alert. Every method of `SPUUserDriver` is called on the main thread.
@MainActor
final class UpdateDriver: NSObject, SPUUserDriver {
    let model = UpdatePanelModel()

    /// The visible window the plate lies over; the app answers with its key
    /// window or the main one, `nil` when every window is closed.
    var hostWindow: () -> NSWindow? = { nil }
    /// A manual check must show its result: the app opens the main window
    /// when no window is on screen.
    var prepareWindow: () -> Void = {}

    private var presented = false
    private var userInitiated = false
    private var newVersion = ""
    private var cancellation: (() -> Void)?
    private var reply: ((SPUUserUpdateChoice) -> Void)?
    private var acknowledgement: (() -> Void)?
    private var received: UInt64 = 0
    private var expected: UInt64 = 0

    // MARK: - SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // The app checks daily (SUEnableAutomaticChecks); sending the system
        // profile is not part of it.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        userInitiated = true
        self.cancellation = cancellation
        showChecking()
        present(creatingWindow: true)
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem,
        state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        newVersion = appcastItem.displayVersionString
        UpdateStatus.available = true
        // Found by a check nobody asked for: the badge is the whole notice.
        guard state.userInitiated || state.stage == .installing else {
            UpdateStatus.busy = false
            reply(.dismiss)
            return
        }
        self.reply = reply
        switch state.stage {
        case .installing:
            // An update already installing: keep it going, the panel only
            // reports it.
            showInstalling()
            self.reply = nil
            reply(.install)
        case .downloaded:
            showReady()
        default:
            showFound()
        }
        present(creatingWindow: state.userInitiated)
        maybeSkipToDownloading()
        maybeSkipToReady()
    }

    /// Dev aids: jump to the downloading or the ready state without a
    /// click, so those states can be screenshotted.
    private func maybeSkipToDownloading() {
        guard ProcessInfo.processInfo.environment["YATT_UPDATE_SKIP_TO_DOWNLOADING"] != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            self.model.set(.downloading(nil), primary: "Отменить", secondary: nil)
            self.model.primaryAction = { [weak self] in self?.cancelDownload() }
            self.model.secondaryAction = { [weak self] in self?.cancelDownload() }
        }
    }

    private func maybeSkipToReady() {
        guard ProcessInfo.processInfo.environment["YATT_UPDATE_SKIP_TO_READY"] != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            self.model.set(.ready(newVersion), primary: "Установить", secondary: "Позже")
            self.model.primaryAction = { [weak self] in self?.choose(.install) }
            self.model.secondaryAction = { [weak self] in self?.choose(.dismiss) }
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        // Our appcast carries no separate release notes; the panel says
        // which version arrives, and that is enough.
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        // As above: the update itself does not depend on the notes.
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        UpdateStatus.available = false
        UpdateStatus.busy = false
        guard userInitiated || presented else {
            acknowledgement()
            return
        }
        self.acknowledgement = acknowledgement
        model.set(.upToDate, primary: "Понятно", secondary: nil)
        model.primaryAction = { [weak self] in self?.acknowledge() }
        model.secondaryAction = { [weak self] in self?.acknowledge() }
        present(creatingWindow: true)
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        guard userInitiated || presented else {
            acknowledgement()
            return
        }
        self.acknowledgement = acknowledgement
        model.set(.failed(failureText(error)), primary: "Понятно", secondary: nil)
        model.primaryAction = { [weak self] in self?.acknowledge() }
        model.secondaryAction = { [weak self] in self?.acknowledge() }
        present(creatingWindow: true)
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        self.cancellation = cancellation
        received = 0
        expected = 0
        showDownloading()
        present(creatingWindow: false)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expected = expectedContentLength
        showDownloading()
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        showDownloading()
    }

    func showDownloadDidStartExtractingUpdate() {
        model.set(.extracting(nil), primary: nil, secondary: nil)
        present(creatingWindow: false)
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        model.set(.extracting(progress), primary: nil, secondary: nil)
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        self.reply = reply
        showReady()
        present(creatingWindow: false)
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        showInstalling()
        present(creatingWindow: false)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        showInstalling()
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        UpdateStatus.busy = false
        reply = nil
        cancellation = nil
        acknowledgement = nil
        userInitiated = false
        presented = false
        PanelSheet.close()
    }

    func showUpdateInFocus() {
        guard presented else { return }
        PanelSheet.bringToFront()
    }

    // MARK: - The panel's states

    /// Sparkle's errors are English; the panel speaks the app's language.
    private func failureText(_ error: any Error) -> String {
        let ns = error as NSError
        guard ns.domain == SUSparkleErrorDomain else {
            return "Не удалось проверить обновление. Попробуйте позже."
        }
        switch ns.code {
        case 2000, 2001:
            return "Не удалось скачать обновление. Проверьте интернет и попробуйте ещё раз."
        case 3000...3002:
            return "Обновление не прошло проверку подписи и не установлено."
        case 4000...4012:
            return "Не удалось установить обновление. Попробуйте позже."
        case 1000...1007:
            return "Не удалось получить сведения об обновлении. Проверьте интернет и попробуйте ещё раз."
        default:
            return "Не удалось проверить обновление. Попробуйте позже."
        }
    }

    private func showChecking() {
        model.set(.checking, primary: "Отменить", secondary: nil)
        model.primaryAction = { [weak self] in self?.cancelCheck() }
        model.secondaryAction = { [weak self] in self?.cancelCheck() }
    }

    private func showFound() {
        model.set(.found(newVersion), primary: "Установить", secondary: "Позже")
        model.primaryAction = { [weak self] in self?.choose(.install) }
        model.secondaryAction = { [weak self] in self?.choose(.dismiss) }
        autoInstallIfAsked()
    }

    private func showDownloading() {
        let fraction = expected > 0 ? Double(received) / Double(expected) : nil
        model.set(.downloading(fraction), primary: "Отменить", secondary: nil)
        model.primaryAction = { [weak self] in self?.cancelDownload() }
        model.secondaryAction = { [weak self] in self?.cancelDownload() }
    }

    private func showReady() {
        model.set(.ready(newVersion), primary: "Установить", secondary: "Позже")
        model.primaryAction = { [weak self] in self?.choose(.install) }
        model.secondaryAction = { [weak self] in self?.choose(.dismiss) }
        autoInstallIfAsked()
    }

    private func showInstalling() {
        model.set(.installing, primary: nil, secondary: nil)
        model.primaryAction = {}
        model.secondaryAction = {}
    }

    // MARK: - Actions

    private func present(creatingWindow: Bool) {
        if presented { return }
        var host = hostWindow()
        if host == nil, creatingWindow {
            prepareWindow()
            host = hostWindow()
        }
        guard let host else { return }
        let view = NSHostingView(rootView: UpdateForm(model: model))
        PanelSheet.present(view, over: host) { [weak self] in
            // A click outside is the quiet answer: cancel, dismiss or
            // acknowledge, whichever the panel offers.
            self?.model.secondaryAction()
        }
        presented = true
    }

    private func choose(_ choice: SPUUserUpdateChoice) {
        let reply = self.reply
        self.reply = nil
        userInitiated = false
        presented = false
        PanelSheet.close()
        reply?(choice)
    }

    /// Dev aid: answer «Установить» without a click, so the download and
    /// install path can be checked headlessly.
    private func autoInstallIfAsked() {
        guard ProcessInfo.processInfo.environment["YATT_UPDATE_AUTO_INSTALL"] != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.choose(.install)
        }
    }

    private func cancelCheck() {
        let cancellation = self.cancellation
        self.cancellation = nil
        presented = false
        UpdateStatus.busy = false
        PanelSheet.close()
        cancellation?()
    }

    private func cancelDownload() {
        let cancellation = self.cancellation
        self.cancellation = nil
        model.set(.checking, primary: "Отменить", secondary: nil)
        model.primaryAction = { [weak self] in self?.cancelCheck() }
        cancellation?()
    }

    private func acknowledge() {
        let acknowledgement = self.acknowledgement
        self.acknowledgement = nil
        userInitiated = false
        presented = false
        PanelSheet.close()
        acknowledgement?()
    }
}

/// The silent probe's answers (`checkForUpdateInformation`): no window, only
/// the badge.
extension UpdateDriver: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        MainActor.assumeIsolated { UpdateStatus.available = true }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        MainActor.assumeIsolated { UpdateStatus.available = false }
    }
}
