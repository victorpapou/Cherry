#if PATCHES_ENABLED
import AppKit
import YattUI

/// Кнопка Славика в тулбаре (только dev build): те же «⋯», что и на табах,
/// и та же анимация — drawOn + точки загораются по одной, пока идёт синк.
/// Клик — синк; когда воркер ответил «пусто» — простой свап на галочку;
/// ещё клик — проверка заново. Цвет кнопки не трогается.
@MainActor
final class SlavikToolbarButton: NSObject {
    /// Единственный способ создать кнопку: в релизной сборке её не существует
    /// вовсе — Славик личный мод юзера (owner 2026-12-19).
    static func make() -> SlavikToolbarButton? {
        guard AppVersion.isDevBuild else { return nil }
        return SlavikToolbarButton()
    }

    /// Контейнер кнопки: держит кнопку и чипсу статуса на её правом верхнем
    /// углу (как чипса готовых чекбоксов на иконке колонки, только без
    /// цифры). Кнопка вырезается вокруг чипсы.
    final class HoverHost: NSView {
        let badge = StatusChip()
        weak var buttonView: NSView?
        var onEnter: (() -> Void)?
        var onExit: (() -> Void)?

        override func layout() {
            super.layout()
            placeBadge()
        }

        /// Чипса на правом верхнем углу кнопки; вокруг неё в кнопке
        /// вырезается дырка (owner 2026-12-19, как placeBadge в колонке).
        func placeBadge() {
            guard let b = buttonView else { return }
            guard !badge.isHidden else {
                b.layer?.mask = nil
                return
            }
            badge.frame = NSRect(
                x: b.frame.maxX - 4, y: b.frame.maxY - 5, width: badge.size.width, height: badge.size.height
            )
            let hole = badge.frame.insetBy(dx: -1.5, dy: -1.5)
                .offsetBy(dx: -b.frame.minX, dy: -b.frame.minY)
            let path = CGMutablePath()
            path.addRect(b.bounds.insetBy(dx: -20, dy: -20))
            path.addPath(TaskImages.continuous(hole, hole.height / 2).cgPath)
            let mask = CAShapeLayer()
            mask.path = path
            mask.fillRule = .evenOdd
            b.wantsLayer = true
            b.layer?.mask = mask
        }

        override func mouseEntered(with event: NSEvent) {
            onEnter?()
        }

        override func mouseExited(with event: NSEvent) {
            onExit?()
        }
    }

    /// Чипса статуса — как DoneBadge, но без числа.
    final class StatusChip: NSView {
        var hovered = false { didSet { needsDisplay = true } }
        private static let height: CGFloat = 13

        var size: NSSize { NSSize(width: Self.height, height: Self.height) }

        override func draw(_ dirtyRect: NSRect) {
            (Palette.contentBG.blended(withFraction: hovered ? 0.3 : 0.18, of: Palette.accent) ?? Palette.accent).setFill()
            TaskImages.continuous(bounds, bounds.height / 2).fill()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    let button: GlassButton
    let host: HoverHost

    private nonisolated(unsafe) var token: (any NSObjectProtocol)?
    private var lastState: SlavikBridge.State?
    /// Идёт анимация: клики пропускаются, новое состояние ждёт её конца.
    private var held = false

    private override init() {
        button = GlassButton(
            frame: .zero,
            glyphs: [Self.glyph],
            style: .glass
        )
        host = HoverHost(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityLabel("Славик")
        button.toolTip = "Славик: проверить новое"
        super.init()
        button.setAction { [weak self] in
            guard self?.held == false else { return }
            SlavikBridge.shared.check()
        }
        (button.glyphView(at: 0) as? NSImageView)?.imageScaling = .scaleNone
        button.frame = host.bounds
        button.autoresizingMask = [.width, .height]
        host.addSubview(button)
        host.buttonView = button
        // Чипса статуса поверх кнопки, на её правом верхнем углу.
        host.addSubview(host.badge)
        host.badge.isHidden = true
        host.onEnter = { [weak self] in self?.mouseEntered() }
        host.onExit = { [weak self] in self?.mouseExited() }
        startPolling()
        token = NotificationCenter.default.addObserver(
            forName: SlavikBridge.stateChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
        apply()
    }

    deinit {
        // Токен — NSObjectProtocol без Sendable; removeObserver сам
        // потокобезопасен, доступа изолированного состояния тут нет.
        if let token { NotificationCenter.default.removeObserver(token) }
    }

    /// Тот же кегль и вес, что у остальных значков тулбара. Фрейм один для
    /// точек и галочки и без растяжения (`.scaleNone` в init) — replace идёт
    /// в одном месте, раскладка не пересчитывается (owner 2026-12-19).
    private static let glyph = GlassButton.Glyph(
        content: .symbol("ellipsis"),
        size: Typography.toolbarPaneIconSize,
        color: Palette.headerGlyph,
        frame: CGRect(x: 6, y: 6, width: 24, height: 24),
        frameIsExact: true
    )

    /// Символы для свапа с той же конфигурацией, что ставит GlassButton
    /// (кегль + вес + цвет палитры), иначе replace меняет цвет. Настоящие
    /// SF-символы, не растр: на них живут эффекты синка (drawOn,
    /// variableColor) — owner 2026-12-19.
    private static func symbolImage(_ name: String, point: CGFloat, weight: NSFont.Weight) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: point, weight: weight))?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [Palette.headerGlyph]))
    }

    private static let dotsImage = symbolImage("ellipsis", point: Typography.toolbarPaneIconSize, weight: .regular)
    private static let checkImage = symbolImage("checkmark", point: Typography.toolbarPaneIconSize, weight: .regular)

    private func apply() {
        let state = SlavikBridge.shared.state
        button.toolTip = switch state {
        case .idle: "Славик: проверить новое"
        case .syncing: "Славик: синк…"
        case .done: "Славик: всё перенесено"
        case .error: "Славик: не подключилось"
        }

        // Пока идёт прошлая анимация, кадр не трогаем: `hold` вернётся сюда
        // и возьмёт свежее состояние.
        guard !held, state != lastState,
              let glyphView = button.glyphView(at: 0) as? NSImageView else { return }
        lastState = state

        let target = state == .done ? Self.checkImage : Self.dotsImage
        if glyphView.image !== target, let target {
            // Нативный свап символа средствами AppKit: старый уходит, новый
            // встаёт — выравнивание и переход делает сама система. Эффекты
            // синка — только после него, иначе слои накладываются.
            glyphView.removeAllSymbolEffects()
            glyphView.setSymbolImage(target, contentTransition: .replace, options: .default)
            hold(Motion.Time.symbolSwap) { [weak self] in self?.spin(glyphView, state) }
        } else {
            spin(glyphView, state)
        }
        // Поповер стоит открытым при ховере — перерисовать с новым текстом.
        if hovered { showPopover() }
        // Чипса статуса: горит, пока мост жив (синк или ошибка).
        setChip(live: state == .syncing || state == .error)
    }

    /// Ровно то, что делает DotsButton на табе, когда агент работает: точки
    /// прорисовываются и загораются по одной, по кругу.
    private func spin(_ glyphView: NSImageView, _ state: SlavikBridge.State) {
        guard state == .syncing, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            glyphView.removeAllSymbolEffects()
            return
        }
        glyphView.addSymbolEffect(.drawOn)
        glyphView.addSymbolEffect(
            .variableColor.iterative.dimInactiveLayers,
            options: .repeat(.periodic(nil, delay: 0.4))
        )
        hold(Motion.Time.minSpin)
    }

    private func hold(_ time: TimeInterval, then: (@MainActor () -> Void)? = nil) {
        held = true
        DispatchQueue.main.asyncAfter(deadline: .now() + time) { [weak self] in
            guard let self else { return }
            self.held = false
            then?()
            if !self.held { self.apply() }
        }
    }

    /// Чипса появляется с фейдом, как на иконке колонки.
    private func setChip(live: Bool) {
        guard host.badge.isHidden == !live else { return }
        host.badge.isHidden = !live
        host.badge.hovered = live && hovered
        if live {
            host.badge.alphaValue = 0
            Glide.alpha(host.badge, to: 1, law: Motion.fast.eased)
        }
        host.placeBadge()
    }

    // MARK: - Поповер (hover → dwell → нативный NSPopover со стрелкой к якорю)

    /// Ховер определяется опросом глобальной позиции курсора: трекинг-зоны
    /// зависят от маршрутизации событий AppKit (активность приложения,
    /// фуллскрины чужих приложений), а позиция курсора — всегда правда.
    private var hovered = false
    private var poll: Timer?
    private let popover = NSPopover()

    private func startPolling() {
        guard poll == nil else { return }
        poll = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollCursor() }
        }
    }

    private func pollCursor() {
        guard let window = button.window, window.isVisible else {
            if hovered { mouseExited() }
            return
        }
        let base = window.convertFromScreen(
            NSRect(origin: NSEvent.mouseLocation, size: .zero)
        ).origin
        let local = button.convert(base, from: nil)
        let inside = button.bounds.insetBy(dx: -6, dy: -6).contains(local)
        if inside, !hovered {
            mouseEntered()
        } else if !inside, hovered {
            mouseExited()
        }
    }

    private func mouseEntered() {
        hovered = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.hovered else { return }
            self.showPopover()
        }
    }

    private func mouseExited() {
        hovered = false
        hidePopover()
    }

    private func showPopover() {
        guard button.window != nil else { return }
        let content = Self.makeContent(lastSync: SlavikBridge.shared.lastSync)
        let controller = NSViewController()
        controller.view = content
        popover.contentViewController = controller
        popover.behavior = .applicationDefined
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.appearance = button.window?.appearance
        if !popover.isShown {
            // Таптик на открытие поповера.
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            host.badge.hovered = true
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func hidePopover() {
        guard popover.isShown else { return }
        host.badge.hovered = false
        popover.performClose(nil)
    }

    /// Содержимое поповера: «Славик» и строка последнего синка, по центру.
    /// Фон и стрелку даёт сам NSPopover.
    private static func makeContent(lastSync: SlavikBridge.LastSync?) -> NSView {
        let padX: CGFloat = 14
        let padY: CGFloat = 10
        let title = NSTextField(labelWithString: "Славик")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor
        let line = NSTextField(labelWithString: lastSyncLine(lastSync))
        line.font = .systemFont(ofSize: 12)
        line.textColor = .secondaryLabelColor
        let titleFit = title.fittingSize
        let lineFit = line.fittingSize
        let width = max(titleFit.width, lineFit.width) + padX * 2
        let height = titleFit.height + 6 + lineFit.height + padY * 2

        let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        // Вью не flipped: сверху — больший y; текст центрируется.
        title.frame = NSRect(
            x: (width - titleFit.width) / 2,
            y: height - padY - titleFit.height,
            width: titleFit.width, height: titleFit.height
        )
        line.frame = NSRect(
            x: (width - lineFit.width) / 2,
            y: height - padY - titleFit.height - 6 - lineFit.height,
            width: lineFit.width, height: lineFit.height
        )
        content.addSubview(title)
        content.addSubview(line)
        return content
    }

    /// Строка поповера: время и склонение «задач/задачи/задачу».
    static func lastSyncLine(_ last: SlavikBridge.LastSync?) -> String {
        guard let last else { return "Ещё не синкалось" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = Calendar.current.isDateInToday(last.date) ? "HH:mm" : "d MMM HH:mm"
        let tasks: String
        let n = last.count
        switch (n % 10, n % 100) {
        case (1, 11): tasks = "\(n) задач"
        case (1, _): tasks = "\(n) задачу"
        case (2...4, 12), (2...4, 13), (2...4, 14): tasks = "\(n) задач"
        case (2...4, _): tasks = "\(n) задачи"
        default: tasks = n == 0 ? "пусто" : "\(n) задач"
        }
        return "Синк в \(formatter.string(from: last.date)) · \(tasks)"
    }
}

#endif
