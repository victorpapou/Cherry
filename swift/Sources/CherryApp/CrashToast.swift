import AppKit
import CherryUI

/// Краш-тост как payload универсальной стопки (owner 2026-12-19): сам
/// рендеринг живёт в `Toasts.swift` — здесь только слова краша, письмо и
/// два облика (пилюля с тапом и карточка с кнопками), которых юзер пока
/// выбирает.
@MainActor
enum CrashToast {
    /// Где отчёт идёт (owner 2026-12-18).
    private static let recipient = "viktorpapou@gmail.com"

    /// Пилюля: тап по всей капсуле предлагает отчёт, крестик закрывает.
    static func pill(_ report: URL) -> Toast {
        Toast(
            id: "crash.pill",
            title: L10n.CrashToast.message,
            close: true,
            duration: 0,
            onTap: {
                share($0, report: report)
                $0.leave()
            },
            orientation: .horizontal
        )
    }

    /// Карточка: те же слова, действия внизу — «Рассказать» и «Не сейчас».
    static func card(_ report: URL) -> Toast {
        Toast(
            id: "crash.card",
            title: L10n.CrashToast.message,
            actions: [
                .init(label: L10n.CrashToast.send) { share($0, report: report) },
                .init(label: L10n.CrashToast.later) { _ in },
            ],
            close: false,
            duration: 0,
            orientation: .vertical
        )
    }

    private static func share(_ view: NSView, report: URL) {
        // Mail с письмом спереди и файлом следом; без настроенной Mail —
        // системная панель поделиться.
        let items: [Any] = [letter(), report]
        if let mail = NSSharingService(named: .composeEmail), mail.canPerform(withItems: items) {
            mail.recipients = [recipient]
            mail.subject = "Cherry crash report"
            mail.perform(withItems: items)
        } else if let host = view.superview {
            // От хоста: сам тост сейчас уйдёт.
            let picker = NSSharingServicePicker(items: [letter().string, report])
            picker.show(relativeTo: view.frame, of: host, preferredEdge: .minY)
        }
    }

    /// Машина под приветствием (owner 2026-12-18: спецификации — в письме).
    private static func specs() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var os = "macOS \(v.majorVersion).\(v.minorVersion)"
        if v.patchVersion > 0 { os = os + "." + String(v.patchVersion) }
        let build = sysctl("kern.osversion")
        let model = sysctl("hw.model")
        let chip = sysctl("machdep.cpu.brand_string")
        let gb = ProcessInfo.processInfo.physicalMemory / (1 << 30)
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] ?? "?"
        let appBuild = info?["CFBundleVersion"] ?? "?"
        return """
        \(os) (сборка \(build))
        \(model) · \(chip) · \(gb) ГБ
        Cherry \(version) (сборка \(appBuild))
        """
    }

    private static func sysctl(_ name: String) -> String {
        var size = 0
        sysctlbyname(name, nil, &size, nil, 0)
        guard size > 0 else { return "?" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname(name, &buf, &size, nil, 0)
        return String(cString: buf)
    }

    /// Письмо: слева — Mail роняет файл левее, что бы абзац ни просил
    /// (owner 2026-12-18). Приветствие полной краской 16 pt, пустая строка,
    /// строки машины вторичной, файл своей строкой.
    private static func letter() -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 4
        let secondary: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: style,
        ]
        let letter = NSMutableAttributedString()
        letter.append(NSAttributedString(string: L10n.CrashToast.mailBody + "\n\n", attributes: [
            .font: NSFont.systemFont(ofSize: 16, weight: .medium),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style,
        ]))
        letter.append(NSAttributedString(string: specs() + "\n\n", attributes: secondary))
        return letter
    }
}
