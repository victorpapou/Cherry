import AppKit
import SwiftUI
import YattUI

// TEMPORARY, dev builds only: the board's head tried in the system's materials
// by hand, live (owner 2026-12-23). Goes away once the values are chosen; the
// words are not localized for that reason. Never in a release: every way in
// asks `AppVersion.isDevBuild`.

/// One theme's head.
struct HeadRecipe: Codable, Equatable {
    /// Off: the head as it is without any of this.
    var on = false
    var material = NSVisualEffectView.Material.headerView.rawValue
    var within = true
    /// The blur's radius, pt; the system's own is 30.
    var blur = 3.0
    /// Of the material over the sharp rows.
    var opacity = 0.8
    /// A colour over it, sRGB, and how much of it. `nil` is the page's own.
    var color: [Double]?
    var share = 0.0

    static let materials: [(name: String, value: NSVisualEffectView.Material)] = [
        ("titlebar", .titlebar), ("selection", .selection), ("menu", .menu), ("popover", .popover),
        ("sidebar", .sidebar), ("headerView", .headerView), ("sheet", .sheet),
        ("windowBackground", .windowBackground), ("hudWindow", .hudWindow), ("fullScreenUI", .fullScreenUI),
        ("toolTip", .toolTip), ("contentBackground", .contentBackground),
        ("underWindowBackground", .underWindowBackground), ("underPageBackground", .underPageBackground),
    ]

    var tint: NSColor {
        guard let color, color.count == 3 else { return Palette.contentBG }
        return NSColor(srgbRed: color[0], green: color[1], blue: color[2], alpha: 1)
    }

    var text: String {
        let name = Self.materials.first { $0.value.rawValue == material }?.name ?? "\(material)"
        let ink = color.map { "#" + $0.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined() } ?? "цвет страницы"
        return """
        \(on ? "включено" : "выключено"), material \(name) (\(material)), \(within ? "withinWindow" : "behindWindow"), \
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
        guard AppVersion.isDevBuild, let data = UserDefaults.standard.data(forKey: key(dark)) else { return HeadRecipe() }
        return (try? JSONDecoder().decode(HeadRecipe.self, from: data)) ?? HeadRecipe()
    }

    /// The archive keeps its own head, to compare with.
    static let nativeKey = "cherry.headTuning.nativeArchive"
    static var archiveIsNative: Bool {
        get { UserDefaults.standard.bool(forKey: nativeKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: nativeKey)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    static func archive(dark: Bool) -> HeadRecipe {
        archiveIsNative ? HeadRecipe() : recipe(dark: dark)
    }

    /// `nil` puts the head back as it was.
    static func set(_ recipe: HeadRecipe?, dark: Bool) {
        UserDefaults.standard.set(recipe.flatMap { try? JSONEncoder().encode($0) }, forKey: key(dark))
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

/// The system's material with a blur of a chosen strength, under a colour.
final class HeadGlass: NSVisualEffectView {
    private var blur: CGFloat = 30

    init() {
        super.init(frame: .zero)
        // The panel takes the keys now and then: the look must not follow.
        state = .active
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Clicks and the cursor stay the head's.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func wear(_ recipe: HeadRecipe) {
        material = NSVisualEffectView.Material(rawValue: recipe.material) ?? .headerView
        blendingMode = recipe.within ? .withinWindow : .behindWindow
        blur = recipe.blur
        alphaValue = recipe.opacity
        needsLayout = true
        soften()
        // A new material's layers come with the next pass.
        DispatchQueue.main.async { [weak self] in self?.soften() }
    }

    override func updateLayer() {
        super.updateLayer()
        soften()
    }

    override func layout() {
        super.layout()
        soften()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in self?.soften() }
    }

    /// The blur's strength is not in the public API: without the layer or its
    /// filter the material stays as the system draws it.
    private func soften() {
        guard let layer, let backdrop = Self.backdrop(in: layer) else { return }
        let old = (backdrop.filters ?? []).compactMap { $0 as? NSObject }
        func isBlur(_ filter: NSObject) -> Bool { filter.value(forKey: "type") as? String == "gaussianBlur" }
        guard let now = old.first(where: isBlur)?.value(forKey: "inputRadius") as? CGFloat, abs(now - blur) > 0.01
        else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.filters = old.map { filter in
            guard isBlur(filter), let copy = filter.copy() as? NSObject else { return filter }
            copy.setValue(blur, forKey: "inputRadius")
            return copy
        }
        // The system takes the picture at an eighth: a weak blur over that
        // would be nothing but the eighth.
        backdrop.setValue(blur < 16 ? 1 : 0.125, forKey: "scale")
        CATransaction.commit()
    }

    private static func backdrop(in layer: CALayer) -> CALayer? {
        if String(describing: type(of: layer)) == "CABackdropLayer" { return layer }
        return layer.sublayers?.lazy.compactMap(backdrop(in:)).first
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
            Toggle("Включить (выключено — шапка как сейчас)", isOn: bind(\.on, turnsOn: false))
            Picker("Материал", selection: bind(\.material)) {
                ForEach(HeadRecipe.materials, id: \.value.rawValue) { item in
                    Text("\(item.name) (\(item.value.rawValue))").tag(item.value.rawValue)
                }
            }
            Picker("Смешивание", selection: bind(\.within)) {
                Text("withinWindow").tag(true)
                Text("behindWindow").tag(false)
            }
            slider("Блюр", bind(\.blur), 0...30, String(format: "%.1f", recipe.blur))
            slider("Непрозрачность", bind(\.opacity), 0...1, "\(Int((recipe.opacity * 100).rounded()))%")
            ColorPicker("Цвет", selection: color, supportsOpacity: false)
            slider("Доля цвета", bind(\.share), 0...1, "\(Int((recipe.share * 100).rounded()))%")
            Toggle("Родная в архиве", isOn: $native)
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

    /// Any knob turned is seen at once: it switches the tuning on.
    private func bind<T>(_ path: WritableKeyPath<HeadRecipe, T>, turnsOn: Bool = true) -> Binding<T> {
        Binding { recipe[keyPath: path] } set: { value in
            recipe[keyPath: path] = value
            if turnsOn { recipe.on = true }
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
