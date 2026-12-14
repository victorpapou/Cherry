import AppKit
import Sparkle
import SwiftUI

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

    /// «0.2.2 (202)».
    static var display: String {
        guard isBundled else { return "dev" }
        return build.isEmpty ? short : "\(short) (\(build))"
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

    @Published var phase: Phase = .checking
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

/// The update window, laid out as the help sheet is (owner 2026-12-14): the
/// app's icon beside the heading, text on the same line as the icon, the
/// capsules across the foot, the sheet's own margins. One size in every state.
/// Sparkle's own driver draws a system alert; this one is drawn by the app,
/// over its dimmed window.
struct UpdateForm: View {
    @ObservedObject var model: UpdatePanelModel

    /// The help sheet's: its width, the text's inset and the buttons'.
    private static let width: CGFloat = 420
    private static let textInset: CGFloat = 30
    private static let buttonInset: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 32, height: 32)
                Text(model.heading)
                    .font(.system(size: 15, weight: .bold))
                    .lineLimit(1)
            }
            // The icon's picture has 3 of clear room round its tile.
            .padding(.leading, Self.textInset - 3)
            .padding(.top, Self.textInset - 3)
            Text(model.detail)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: 34, alignment: .topLeading)
                .padding(.horizontal, Self.textInset)
                .padding(.top, 12)
            // Its room stays when a state has no bar.
            ZStack(alignment: .leading) {
                Color.clear
                progress
            }
            .frame(height: 16)
                .padding(.horizontal, Self.textInset)
                .padding(.top, 8)
            buttons
                .frame(height: 32)
                .padding(.horizontal, Self.buttonInset)
                .padding(.top, 16)
                .padding(.bottom, Self.buttonInset)
        }
        .frame(width: Self.width, alignment: .leading)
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
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        }
        .buttonStyle(SheetCapsule())
    }
}

/// The help sheet's «Понятно» (`SheetButton`) for SwiftUI forms: the same
/// fills at rest, under the pointer and pressed.
private struct SheetCapsule: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Plate(label: configuration.label, pressed: configuration.isPressed)
    }

    private struct Plate<Label: View>: View {
        let label: Label
        let pressed: Bool
        @State private var hovered = false
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            label
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(Capsule().fill(Color.white.opacity(
                    SheetButton.fill(dark: scheme == .dark, hovered: hovered, pressed: pressed)
                )))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                .contentShape(Capsule())
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.15), value: hovered)
        }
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
        self.reply = reply
        // A scheduled check does not pull the window from under the user:
        // with no visible window the update waits for the next check.
        guard state.userInitiated || hostWindow() != nil else {
            reply(.dismiss)
            self.reply = nil
            return
        }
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
