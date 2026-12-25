import AppKit
import SwiftUI
import CherryUI

// TEMPORARY, dev builds only: the head (`HeadVeil`) tried by hand, live (owner
// 2026-12-23). Once the values are chosen they become `HeadRecipe`'s own and
// this file goes; the words are not localized for that reason. In a release
// `recipe` is always the standard one and the archive's head always ours.

extension HeadRecipe {
    static let materials: [(name: String, value: NSVisualEffectView.Material)] = [
        ("titlebar", .titlebar), ("selection", .selection), ("menu", .menu), ("popover", .popover),
        ("sidebar", .sidebar), ("headerView", .headerView), ("sheet", .sheet),
        ("windowBackground", .windowBackground), ("hudWindow", .hudWindow), ("fullScreenUI", .fullScreenUI),
        ("toolTip", .toolTip), ("contentBackground", .contentBackground),
        ("underWindowBackground", .underWindowBackground), ("underPageBackground", .underPageBackground),
    ]

    var text: String {
        let name = Self.materials.first { $0.value.rawValue == material }?.name ?? "\(material)"
        let look = film
            ? "плёнка: размытие \(String(format: "%.1f", near)) и \(String(format: "%.1f", far)) на \(Int((farOpacity * 100).rounded()))%, цвет страницы \(Int((filmShare * 100).rounded()))%; "
            : "прежняя: "
        let ink = color.map { "#" + $0.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined() } ?? "цвет страницы"
        return look + """
        material \(name) (\(material)), \(within ? "withinWindow" : "behindWindow"), \
        блюр \(String(format: "%.1f", blur)), непрозрачность \(Int((opacity * 100).rounded()))%, \
        цвет \(ink) \(Int((share * 100).rounded()))%
        """
    }
}

@MainActor
enum HeadTuning {
    static let changed = Notification.Name("cherry.headTuning")
    private static func key(_ dark: Bool) -> String { "cherry.headTuning.\(dark ? "dark" : "light")" }

    static func recipe(dark: Bool) -> HeadRecipe {
        guard AppVersion.isDevBuild, let data = UserDefaults.standard.data(forKey: key(dark)),
              let kept = try? JSONDecoder().decode(HeadRecipe.self, from: data), kept.on else { return .standard }
        return kept
    }

    /// `nil` goes back to the standard one.
    static func set(_ recipe: HeadRecipe?, dark: Bool) {
        UserDefaults.standard.set(recipe.flatMap { try? JSONEncoder().encode($0) }, forKey: key(dark))
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// The archive's page under the system's own bar, to compare with.
    private static let nativeKey = "cherry.headTuning.nativeArchive"
    static var archiveIsNative: Bool {
        get { AppVersion.isDevBuild && UserDefaults.standard.bool(forKey: nativeKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: nativeKey)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }
}

// MARK: - The panel

@MainActor
final class HeadTuningPanel {
    static let shared = HeadTuningPanel()
    private var panel: NSPanel?

    func show(over window: NSWindow?, archive: @escaping () -> Void) {
        let panel = self.panel ?? {
            let made = NSPanel(
                contentRect: .zero, styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                backing: .buffered, defer: true
            )
            made.title = "Шапка доски и архива (dev)"
            made.isFloatingPanel = true
            // The board stays the active window while the knobs turn.
            made.becomesKeyOnlyIfNeeded = true
            made.isReleasedWhenClosed = false
            return made
        }()
        let fresh = self.panel == nil
        self.panel = panel
        let dark = (window ?? panel).effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        panel.contentViewController = NSHostingController(rootView: HeadTuningView(dark: dark, archive: archive))
        if fresh, let window {
            panel.setFrameTopLeftPoint(NSPoint(x: window.frame.midX, y: window.frame.midY))
        }
        panel.orderFront(nil)
    }
}

private struct HeadTuningView: View {
    @State var dark: Bool
    let archive: () -> Void
    @State private var recipe = HeadRecipe()
    @State private var copied = false
    @State private var native = HeadTuning.archiveIsNative

    var body: some View {
        Form {
            Picker("Тема", selection: $dark) {
                Text("Тёмная").tag(true)
                Text("Светлая").tag(false)
            }
            .pickerStyle(.segmented)
            Picker("Материал", selection: bind(\.material)) {
                ForEach(HeadRecipe.materials, id: \.value.rawValue) { item in
                    Text("\(item.name) (\(item.value.rawValue))").tag(item.value.rawValue)
                }
            }
            Picker("Смешивание", selection: bind(\.within)) {
                Text("withinWindow").tag(true)
                Text("behindWindow").tag(false)
            }
            Toggle("Плёнка, как у системной шапки", isOn: bind(\.film))
            ColorPicker("Цвет", selection: color, supportsOpacity: false)
            if recipe.film {
                slider("Блюр копии", bind(\.near), 0...10, String(format: "%.1f", recipe.near))
                slider("Блюр дымки", bind(\.far), 0...30, String(format: "%.1f", recipe.far))
                slider("Дымка", bind(\.farOpacity), 0...1, "\(Int((recipe.farOpacity * 100).rounded()))%")
                slider("Доля цвета", bind(\.filmShare), 0...1, "\(Int((recipe.filmShare * 100).rounded()))%")
            } else {
                slider("Блюр", bind(\.blur), 0...30, String(format: "%.1f", recipe.blur))
                slider("Непрозрачность", bind(\.opacity), 0...1, "\(Int((recipe.opacity * 100).rounded()))%")
                slider("Доля цвета", bind(\.share), 0...1, "\(Int((recipe.share * 100).rounded()))%")
            }
            Toggle("Родная в архиве (страница)", isOn: $native)
                .onChange(of: native) { _, now in HeadTuning.archiveIsNative = now }
            HStack {
                Button("Сбросить") {
                    HeadTuning.set(nil, dark: dark)
                    recipe = HeadRecipe()
                }
                Button(copied ? "Скопировано" : "Скопировать значения") { copy() }
                Button("Доска / архив") { archive() }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { recipe = HeadTuning.recipe(dark: dark) }
        .onChange(of: dark) { _, now in recipe = HeadTuning.recipe(dark: now) }
    }

    private func slider(
        _ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ text: String
    ) -> some View {
        LabeledContent(name) {
            HStack {
                Slider(value: value, in: range)
                Text(text).monospacedDigit().frame(width: 44, alignment: .trailing)
            }
        }
    }

    /// Any knob turned is seen at once.
    private func bind<T>(_ path: WritableKeyPath<HeadRecipe, T>) -> Binding<T> {
        Binding { recipe[keyPath: path] } set: { value in
            recipe[keyPath: path] = value
            copied = false
            HeadTuning.set(recipe, dark: dark)
        }
    }

    private var color: Binding<Color> {
        Binding {
            var page = recipe.tint
            NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                page = page.usingColorSpace(.sRGB) ?? page
            }
            return Color(nsColor: page)
        } set: { value in
            guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
            bind(\.color).wrappedValue = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map(Double.init)
        }
    }

    private func copy() {
        let text = "Тёмная: \(HeadTuning.recipe(dark: true).text)\nСветлая: \(HeadTuning.recipe(dark: false).text)"
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(text, forType: .string)
    }
}
