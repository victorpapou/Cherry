import AppKit
import CherryUI

/// Универсальный тост — payload в духе Nuxt UI `toast.add` (owner
/// 2026-12-19): слова, вторая строка, действия, крестик, время жизни. Из
/// коробки знаем два облика — пилюля (horizontal, слова и крестик в ряд,
/// как вкладка) и карточка (vertical, действия внизу). Никакой конкретики
/// про краши внутри: краш — просто один из payload'ов.
struct Toast {
    /// Дедупликация (Nuxt UI: тот же id не плодит копий).
    var id: String
    var title: String
    var description: String?
    var actions: [Action] = []
    /// Крестик (Nuxt UI `close`); на пилюле справа, на карточке в углу.
    var close: Bool = true
    /// Секунды до автозакрытия; 0 — держится, пока не закроют (Nuxt UI:
    /// `duration: 0`).
    var duration: TimeInterval = 0
    /// Клик по всей пилюле (у карточки нет — у неё кнопки); тост приходит
    /// аргументом — фолбэк share-панели нуждается в вью.
    var onTap: ((ToastView) -> Void)?
    /// Вызван, когда тост ушёл — как Nuxt UI `onUpdate:open` (open: false).
    var onDismissed: (() -> Void)?

    /// Кнопка действия (Nuxt UI `actions`): подпись и что сделать; почти
    /// всякое действие закрывает тост (`closes: false` — нет).
    struct Action {
        let label: String
        let handler: (ToastView) -> Void
        var closes: Bool = true
    }

    /// Облик: слова и крестик в ряд — или слова сверху, действия снизу.
    enum Orientation { case horizontal, vertical }
    var orientation: Orientation = .horizontal
}

/// What stands in the window's bottom row. A toast anchors to it the way a
/// popover does to its button: over whatever holds its place (owner 2026-12-22).
@MainActor
enum FooterSlot {
    static let views = NSHashTable<NSView>.weakObjects()

    /// Their frames in the host (flipped), those that show in the bottom row.
    static func rects(in host: NSView) -> [NSRect] {
        views.allObjects.compactMap { view in
            guard view !== host, view.window === host.window, !view.isHiddenOrHasHiddenAncestor,
                  view.alphaValue > 0, view.bounds.width > 0 else { return nil }
            let rect = host.convert(view.bounds, from: view)
            let row = host.bounds.maxY - Layout.columnFooterHeight
            return rect.maxY > row && rect.minY < host.bounds.maxY ? rect : nil
        }
    }

    /// The bottom of a toast `width` wide: the row's own, or over what is there.
    static func bottom(_ row: CGFloat, width: CGFloat, centerX: CGFloat, over rects: [NSRect], gap: CGFloat) -> CGFloat {
        let left = centerX - width / 2 - gap, right = centerX + width / 2 + gap
        return rects.filter { $0.maxX > left && $0.minX < right }.reduce(row) { min($0, $1.minY - gap) }
    }
}

/// Toaster (Nuxt UI `Toaster`): держит стопку, раскладывает её над точкой
/// привязки, дедуплицирует по id, держит лимит; пришедшие разом тосты
/// поднимаются волной — каждый следующий на бит позже, с намёком пружины.
/// Свёрнутая стопка (Sonner): тосты лежат друг на друге, чуть показываясь
/// из-под переднего; ховер над стопкой раскладывает их, увод — сворачивает.
@MainActor
final class ToastCenter {
    private(set) var toasts: [ToastView] = []
    /// Сколько тостов жить разом (owner 2026-12-19: три — больше в стопку
    /// не рисуем).
    var max = 3
    private var lastArrival: Date?
    private var batchIndex = 0

    /// Свёрнута ли стопка (не ховерят) (owner 2026-12-19).
    var expanded = false
    /// Насколько тост позади выглядывает из-под переднего (collapsed).
    private static let peek: CGFloat = 10
    /// Ховер над стопкой — 20 Hz опрос, как у меню: tracking-area на
    /// стеклянных тарелках после первого входа молчат.
    private var hoverTimer: Timer?
    private var centerX: CGFloat = 0
    private var anchorY: CGFloat = 0
    /// The height of the row's buttons: a lower toast stands on their middle.
    private var rowHeight: CGFloat = 0
    /// Where the front toast was last put.
    private var placedBottom: CGFloat = 0

    /// Хост добавляет тост в дерево сам: порядок слоёв — его дело.
    private let addSubviewToHost: (NSView) -> Void
    private weak var host: NSView?

    init(host: NSView, placement: @escaping (NSView) -> Void) {
        self.host = host
        self.addSubviewToHost = placement
    }

    func add(_ payload: Toast) {
        // Дедупликация по id: тот же тост не приходит дважды. Уходящий не
        // в счёт — его id уже свободен.
        if toasts.contains(where: { $0.payload.id == payload.id && !$0.leaving }) { return }

        let view = ToastView(payload: payload)
        view.dismissed = { [weak self, weak view] in self?.dismissed(view) }
        // Пока тост летел, раскладка его обходила — догоняет по прилёте.
        view.landed = { [weak self] in self?.layoutStack() }
        addSubviewToHost(view)
        toasts.append(view)

        // Лимит стопки: старшие уходят сразу, без церемоний.
        while toasts.count > max {
            let oldest = toasts.removeFirst()
            oldest.removeFromSuperview()
            oldest.payload.onDismissed?()
        }

        // Волна (owner 2026-12-19): пришедшие разом тосты поднимаются по
        // очереди — каждый следующий на бит позже; в стопке чуть пружины.
        let now = Date()
        if let last = lastArrival, now.timeIntervalSince(last) > Self.batchWindow {
            batchIndex = 0
        }
        lastArrival = now
        let wave = batchIndex
        batchIndex += 1
        // Новый встаёт сразу на место, остальные подвигаются сами; подъём
        // начинается уже от готового фрейма.
        host?.needsLayout = true
        host?.layoutSubtreeIfNeeded()
        layoutStack()
        if wave == 0 {
            view.appear()
        } else {
            view.alphaValue = 0
            let spring = Motion.slow.bouncy1
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.stagger * Double(wave)) { [weak view] in
                view?.appear(spring: spring)
            }
        }
        startHoverPoll()
    }

    private func dismissed(_ view: ToastView?) {
        guard let view else { return }
        toasts.removeAll { $0 === view }
        view.removeFromSuperview()
        if toasts.isEmpty {
            hoverTimer?.invalidate()
            hoverTimer = nil
            expanded = false
        }
        host?.needsLayout = true
        view.payload.onDismissed?()
    }

    /// Раскладка стопки: первый тост стоит в ряду нижних кнопок, а если
    /// место занято — на 6 pt над тем, что его держит.
    /// Свёрнуто — тосты лежат друг на друге, каждый следующий выглядывает
    /// на 10 pt из-под переднего (передний — самый свежий); ховер
    /// раскладывает с зазором 6 pt (owner 2026-12-19).
    func place(centerX: CGFloat, anchorY: CGFloat, rowHeight: CGFloat = 0) {
        self.centerX = centerX
        self.anchorY = anchorY
        self.rowHeight = rowHeight
        layoutStack()
    }

    private func layoutStack() {
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for (toast, target, behind) in stackFrames() {
            if toast.rising { continue }
            // Ещё не стоял нигде (или без окна) — ставим без полёта из угла.
            let fresh = toast.frame.width == 0 || toast.window == nil || still
            toast.setBehind(behind, animated: !fresh)
            if fresh {
                toast.frame = target
                toast.layoutSubtreeIfNeeded()
            } else if toast.frame != target || Glide.isMovingY(toast) {
                Glide.frame(toast, to: target, spring: Motion.fast.eased)
            }
        }
    }

    /// Целевые фреймы стопки. Передний — самый свежий — всегда сидит на
    /// якоре (flipped: выше — меньший y). Раскрыто: старшие идут вверх с
    /// зазором 6. Свёрнуто: старшие — тарелки ростом с передний, уже на
    /// 8 pt с каждого бока за слой и выше на 10 pt, без слов.
    private func stackFrames() -> [(ToastView, NSRect, Bool)] {
        let live = toasts.filter { !$0.leaving }
        guard let front = live.last else { return [] }
        let frontSize = front.plateSize
        let bottomLine = frontBottom(frontSize)
        placedBottom = bottomLine
        var y = bottomLine
        return live.reversed().enumerated().map { depth, toast in
            var size = toast.plateSize
            let behind = !expanded && depth > 0
            var bottom = y
            if behind {
                size = NSSize(width: frontSize.width - 16 * CGFloat(depth), height: frontSize.height)
                bottom = bottomLine - Self.peek * CGFloat(depth)
            }
            let frame = NSRect(
                x: (centerX - size.width / 2).rounded(), y: bottom - size.height,
                width: size.width, height: size.height
            )
            y = frame.minY - Self.stackGap
            return (toast, frame, behind)
        }
    }

    private func frontBottom(_ size: NSSize) -> CGFloat {
        let row = anchorY - Swift.max(0, rowHeight - size.height) / 2
        guard let host else { return row }
        return FooterSlot.bottom(row, width: size.width, centerX: centerX, over: FooterSlot.rects(in: host), gap: Self.stackGap)
    }

    /// Ховер: 20 Hz опрос курсора над объединением стопки (owner 2026-12-19).
    private func startHoverPoll() {
        guard hoverTimer == nil else { return }
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateHover() }
        }
    }

    private func updateHover() {
        guard let host, !toasts.isEmpty, host.window != nil else { return }
        // What holds the row came, went or grew: the stack glides after it.
        if let front = toasts.last(where: { !$0.leaving }), frontBottom(front.plateSize) != placedBottom {
            layoutStack()
        }
        let screen = NSEvent.mouseLocation
        let windowPoint = host.window!.convertPoint(fromScreen: screen)
        let point = host.convert(windowPoint, from: nil)
        let union = toasts.reduce(NSRect.null) { $0.union($1.frame) }
        // Чужое окно поверх стопки — это не ховер над ней.
        let top = NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0)
        let want = top == host.window!.windowNumber && union.insetBy(dx: -4, dy: -4).contains(point)
        if want != expanded {
            expanded = want
            layoutStack()
        }
    }

    static let batchWindow: TimeInterval = 0.2
    static let stagger: TimeInterval = 0.09
    private static let stackGap: CGFloat = 6
}

/// Кнопка действия тоста — доля нижнего ряда, как в модалках старых iOS
/// (owner 2026-12-19): слова между разделителями, заливка только под
/// мышью; углы режет карточка.
final class ToastButton: NSView {
    /// Слово внутри; внутренняя — радиусам тестов не помеха.
    private let label: NSTextField
    private let wash = HoverFill(alpha: 0.08)
    private let click = PressButton()
    private var hovered = false { didSet { tint() } }
    private var pressed = false { didSet { tint() } }
    var onTap: (() -> Void)?
    /// Ширина по словам; карточка растягивает кнопки шире.
    private(set) var naturalWidth: CGFloat = 0

    /// Ширина — от слов плюс поля по бокам, как у ряда меню.
    init(_ title: String) {
        let font = NSFont.systemFont(ofSize: 13)
        let textWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        label = NSTextField(labelWithString: title)
        super.init(frame: NSRect(x: 0, y: 0, width: textWidth + 24, height: 28))
        naturalWidth = textWidth + 24
        wantsLayer = true

        // Слово — как у ряда меню: полный шрифт, по центру тарелки, без
        // подрезки (`fittingSize` даёт ровный бокс строки).
        label.font = font
        label.textColor = NSColor.labelColor.withAlphaComponent(0.85)
        label.setAccessibilityElement(false)
        wash.radius = 0
        wash.frame = bounds
        addSubview(wash, positioned: .below, relativeTo: nil)
        addSubview(label)
        click.title = ""
        click.target = self
        click.action = #selector(tapped)
        click.isBordered = false
        click.isTransparent = true
        click.frame = bounds
        click.setAccessibilityLabel(title)
        click.onPressHoldChanged = { [weak self] in self?.pressed = $0 }
        addSubview(click)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func tapped() { onTap?() }

    override func layout() {
        super.layout()
        wash.frame = bounds
        click.frame = bounds
        let size = label.fittingSize
        label.frame = NSRect(
            x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
            width: size.width, height: size.height
        )
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    private func tint() {
        // Нажатие — вдвое гуще ховера: две заливки друг на друге.
        layer?.backgroundColor = pressed ? NSColor.labelColor.withAlphaComponent(0.08).cgColor : nil
        Glide.alpha(wash, to: hovered || pressed ? 1 : 0, law: Motion.faster.eased)
    }
}

/// Прозрачная кнопка, которая сообщает о нажатии.
private final class PressButton: PressHoldButton {}

/// Универсальный тост-вью (Nuxt UI `Toast`): рендерит payload — пилюлю или
/// карточку. Вся анимация — на нашем Glide: подъём из-за островка с фейдом,
/// съезд обратно при уходе.
final class ToastView: NSView, PointerZones {
    let payload: Toast

    var dismissed: (() -> Void)?

    private let surface: NSView
    private let content = ToastFace()
    private let titleLabel: NSTextField
    /// Только у пилюли: окно, в котором длинные слова едут по кругу.
    let marquee: Marquee?
    private let descriptionLabel: NSTextField?
    /// Кнопки действий — внутренние для тестов (owner 2026-12-19).
    let actionButtons: [ToastButton]
    /// Разделители ряда кнопок. CUSTOM-VIEW: линии (§6.1).
    private let rules: [NSBox]
    private let close: Xmark?

    // Пилюля (вкладка): высота, крестик по центру торца.
    private static let pillHeight: CGFloat = 30
    private static let pillLeading: CGFloat = 8
    private static let pillSpacing: CGFloat = 6
    private static let xmarkSide: CGFloat = 22
    private static let xmarkInset: CGFloat = 4
    // Карточка: слова сверху, действия снизу.
    private static let cardTextPadX: CGFloat = 12
    private static let cardPadTop: CGFloat = 12
    /// Шире тост не растёт: карточка складывает строки, пилюля крутит.
    static let maxWidth: CGFloat = 240
    private static let cardRadius: CGFloat = 16
    private static let titleHeight: CGFloat = 18
    private static let descriptionGap: CGFloat = 3
    private static let actionsGap: CGFloat = 12
    private static let buttonHeight: CGFloat = pillHeight
    private var isPill: Bool { payload.orientation == .horizontal }

    /// Место под крестик (или поле) справа в пилюле.
    private var pillTail: CGFloat {
        close == nil ? Self.pillLeading : Self.pillSpacing + Self.xmarkSide + Self.xmarkInset
    }

    private var pillTextWidth: CGFloat {
        ceil(titleLabel.attributedStringValue.size().width) + 4
    }

    /// Ширина карточки: по словам до `maxWidth`, но не уже своих кнопок.
    private var cardWidth: CGFloat {
        var title = ceil(titleLabel.attributedStringValue.size().width) + 4
        // Крестик в углу не наезжает на заголовок по центру.
        if close != nil { title += 2 * Self.xmarkSide }
        let description = descriptionLabel.map {
            ceil($0.attributedStringValue.size().width) + 4
        } ?? 0
        let count = CGFloat(actionButtons.count)
        // Кнопки делят ширину поровну — мерим по самой широкой.
        let widest = actionButtons.map(\.naturalWidth).max() ?? 0
        let row = widest * count
        return max(min(max(title, description) + Self.cardTextPadX * 2, Self.maxWidth), row)
    }

    /// Высота сложенных строк при такой ширине.
    private func wrapped(_ label: NSTextField, width: CGFloat) -> CGFloat {
        ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height ?? 0)
    }

    /// Размер тарелки — из слов и кнопок.
    var plateSize: NSSize {
        if isPill {
            return NSSize(
                width: min(Self.pillLeading + pillTextWidth + pillTail, Self.maxWidth),
                height: Self.pillHeight
            )
        }
        let width = cardWidth
        let text = width - Self.cardTextPadX * 2
        var height = Self.cardPadTop + wrapped(titleLabel, width: text)
        if let descriptionLabel {
            height += Self.descriptionGap + wrapped(descriptionLabel, width: text)
        }
        height += actionButtons.isEmpty ? Self.cardPadTop : Self.actionsGap + Self.buttonHeight
        return NSSize(width: width, height: height)
    }

    init(payload: Toast) {
        self.payload = payload
        let pill = payload.orientation == .horizontal
        let radius = pill ? Self.pillHeight / 2 : Self.cardRadius
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = radius
            if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
            surface = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.wantsLayer = true
            effect.layer?.cornerRadius = radius
            effect.layer?.cornerCurve = .continuous
            surface = effect
        }
        titleLabel = ToastLabel(payload.title)
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.textColor = Palette.textPrimary
        titleLabel.lineBreakMode = .byClipping
        if !pill { Self.wrap(titleLabel) }
        marquee = pill ? Marquee(titleLabel) : nil
        titleLabel.setAccessibilityLabel(payload.title)

        if let description = payload.description {
            let line = ToastLabel(description)
            line.font = .systemFont(ofSize: 12)
            line.textColor = Palette.textSecondary
            Self.wrap(line)
            descriptionLabel = line
        } else {
            descriptionLabel = nil
        }

        actionButtons = payload.actions.map { Self.actionButton($0.label) }
        close = payload.close ? Xmark() : nil
        rules = actionButtons.map { _ in
            let rule = NSBox()
            rule.boxType = .custom
            rule.borderWidth = 0
            rule.fillColor = .separatorColor
            return rule
        }
        super.init(frame: .zero)

        // Заливка крайних кнопок не вылезает за углы карточки.
        if !pill {
            content.wantsLayer = true
            content.layer?.cornerRadius = Self.cardRadius
            content.layer?.cornerCurve = .continuous
            content.layer?.masksToBounds = true
        }

        close?.dismiss = { [weak self] in self?.leave() }
        for (button, action) in zip(actionButtons, payload.actions) {
            button.onTap = { [weak self] in
                guard let self else { return }
                action.handler(self)
                if action.closes { self.leave() }
            }
        }

        content.addSubview(marquee ?? titleLabel)
        if let descriptionLabel { content.addSubview(descriptionLabel) }
        actionButtons.forEach(content.addSubview)
        rules.forEach(content.addSubview)
        if let close { content.addSubview(close) }
        // The glass holds the content; the pre-26 popover is a bare plate
        // under it (as the timer island does).
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView {
            glass.contentView = content
            addSubview(surface)
        } else {
            addSubview(surface)
            addSubview(content)
        }
        // Пилюля — одна большая кнопка; карточка — группа своих.
        setAccessibilityElement(isPill)
        if isPill { setAccessibilityRole(.button) }
        setAccessibilityLabel(payload.title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func wrap(_ label: NSTextField) {
        label.usesSingleLineMode = false
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.alignment = .center
    }

    /// Кнопка действия: ряд popover-меню — мойка с ховером, слова в ней,
    /// концентрические скругления (owner 2026-12-19).
    private static func actionButton(_ title: String) -> ToastButton {
        ToastButton(title)
    }

    override func layout() {
        super.layout()
        surface.frame = bounds
        content.frame = bounds
        if isPill {
            let mid = bounds.midY
            marquee?.frame = NSRect(
                x: Self.pillLeading, y: mid - 9,
                width: bounds.width - Self.pillLeading
                    - (close == nil ? Self.pillLeading : Self.xmarkSide + Self.xmarkInset),
                height: Self.titleHeight
            )
            marquee?.textWidth = pillTextWidth
            // Concentric with the tab's round end.
            let inset = (bounds.height - Self.xmarkSide) / 2
            close?.frame = NSRect(
                x: bounds.width - inset - Self.xmarkSide, y: inset,
                width: Self.xmarkSide, height: Self.xmarkSide
            )
            return
        }
        // Карточка раскладывается сразу в свой полный рост, даже пока
        // тарелка ещё растёт: слова не переносятся на ходу, а открываются
        // из-под краёв (owner 2026-12-19).
        let plate = plateSize
        let left = ((bounds.width - plate.width) / 2).rounded()
        let bottom = bounds.height - plate.height
        let text = plate.width - Self.cardTextPadX * 2
        var y = bounds.height - Self.cardPadTop
        for label in [titleLabel, descriptionLabel].compactMap({ $0 }) {
            if label === descriptionLabel { y -= Self.descriptionGap }
            let height = wrapped(label, width: text)
            y -= height
            label.frame = NSRect(x: left + Self.cardTextPadX, y: y, width: text, height: height)
        }
        if !actionButtons.isEmpty {
            let width = plate.width / CGFloat(actionButtons.count)
            for (index, button) in actionButtons.enumerated() {
                button.frame = NSRect(x: left + CGFloat(index) * width, y: bottom, width: width, height: Self.buttonHeight)
            }
            // Волосяные линии: над рядом и между долями.
            let line = 1 / (window?.backingScaleFactor ?? 2)
            rules.first?.frame = NSRect(x: left, y: bottom + Self.buttonHeight, width: plate.width, height: line)
            for (index, rule) in rules.dropFirst().enumerated() {
                rule.frame = NSRect(
                    x: left + CGFloat(index + 1) * width - line / 2, y: bottom, width: line, height: Self.buttonHeight
                )
            }
        }
        // Крестик в правом верхнем углу карточки.
        close?.frame = NSRect(
            x: left + plate.width - Self.xmarkInset - Self.xmarkSide,
            y: bounds.height - Self.xmarkInset - Self.xmarkSide,
            width: Self.xmarkSide, height: Self.xmarkSide
        )
    }

    /// Пилюля — единая цель: нажатие садится в лицо, крестик ведёт себя
    /// сам. Карточка отдаёт дерево самому себе — её кнопки держат клики.
    override func hitTest(_ point: NSPoint) -> NSView? {
        // Тарелка из-за спины переднего без слов — и без кликов по ним.
        if behind { return super.hitTest(point) == nil ? nil : self }
        guard isPill else { return super.hitTest(point) }
        let p = convert(point, from: superview)
        // Зона креста (owner 2026-12-19): кнопка плюс 6 pt запаса, клип по
        // капсуле — в 22 pt по 30 pt капсуле легко промахнуться. Роутинг
        // здесь, потому что AppKit не вызывает hitTest сабвью вне фрейма.
        if let zone = closeZone, zone.contains(p) { return close }
        let hit = super.hitTest(point)
        return hit == nil || hit is Xmark ? hit : content
    }

    /// Зона креста в координатах тоста; nil до первой раскладки.
    private var closeZone: NSRect? {
        guard bounds.width > 0, let close else { return nil }
        return close.frame.insetBy(dx: -6, dy: -6).intersection(bounds)
    }

    func pointer(at point: NSPoint, flags: NSEvent.ModifierFlags) -> NSCursor? {
        bounds.contains(convert(point, from: nil)) ? .pointingHand : nil
    }

    /// Клик по капсуле пилюли — `onTap` (owner 2026-12-18: submit — клик,
    /// отпущенный внутри, не нажатие). У карточки лицо не отвечает.
    private var pressed = false

    override func accessibilityPerformPress() -> Bool {
        guard isPill, !leaving else { return false }
        payload.onTap?(self)
        return true
    }

    /// Свёрнут за передним: пустая тарелка.
    private(set) var behind = false

    func setBehind(_ on: Bool, animated: Bool) {
        guard on != behind else { return }
        behind = on
        // За спиной переднего тост молчит и для VoiceOver.
        content.setAccessibilityHidden(on)
        if animated {
            Glide.alpha(content, to: on ? 0 : 1, law: Motion.fast.eased)
        } else {
            content.alphaValue = on ? 0 : 1
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isPill, !behind, !leaving else { return }
        pressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isPill else { return }
        pressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard isPill else { return }
        let inside = pressed && bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { payload.onTap?(self) }
    }

    /// Как далеко тост едет: короткий аккуратный подъём из-за островка, не
    /// карабканье от низа окна (owner 2026-12-19).
    private static let travel: CGFloat = 8

    /// Подъём из-за островка (owner 2026-12-19): тост стартует спрятанным
    /// за пилюлей — она рисуется поверх — и встаёт на место; фейд ведёт
    /// края, торчащие мимо пилюли. Волна (несколько сразу) даёт пружину.
    private(set) var rising = false
    private(set) var leaving = false
    var landed: (() -> Void)?

    func appear(spring: Spring = Motion.slow.eased) {
        guard !leaving else { return }
        // Автожизнь (Nuxt UI `duration`); 0 — держится, пока не закроют.
        if payload.duration > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + payload.duration) { [weak self] in
                self?.leave()
            }
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            alphaValue = 1
            return
        }
        let target = frame.origin
        // Flipped coordinates: вниз экрана — больший y, старт ниже места.
        setFrameOrigin(NSPoint(x: target.x, y: target.y + Self.travel))
        rising = true
        alphaValue = 0
        Glide.origin(self, to: target, spring: spring) { [weak self] in
            self?.rising = false
            self?.landed?()
        }
        Glide.alpha(self, to: 1, law: Motion.slow.eased)
    }

    func leave() {
        // Второй клик по уходящему ничего не делает.
        guard !leaving else { return }
        leaving = true
        rising = false
        // Хост снимает тост со стопки: съезд обратно за островок с фейдом
        // (owner 2026-12-19).
        let finish: () -> Void = { [weak self] in
            self?.dismissed?()
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finish()
            return
        }
        Glide.alpha(self, to: 0, law: Motion.fast.eased, done: finish)
        Glide.origin(
            self,
            to: NSPoint(x: frame.minX, y: frame.minY + Self.travel),
            spring: Motion.fast.eased
        )
    }
}

/// Бегущая строка, как на старых плеерах (owner 2026-12-19): не влезшие
/// слова постоят, уедут по кругу влево и снова встанут; края тают. Reduce
/// Motion — стоят, правый край тает, целиком слова в подсказке.
/// CUSTOM-VIEW: бегущей строки в AppKit нет.
final class Marquee: NSView {
    private let label: NSTextField
    private let strip = MarqueeStrip()
    private let fade = CAGradientLayer()
    var textWidth: CGFloat = 0 { didSet { needsLayout = true } }
    private(set) var scrolls = false

    init(_ label: NSTextField) {
        self.label = label
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(label)
        strip.wantsLayer = true
        addSubview(strip)
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scrolls = textWidth > bounds.width + 0.5
        let loop = textWidth + Motion.Marquee.gap
        strip.frame = NSRect(x: 0, y: 0, width: loop + textWidth, height: bounds.height)
        label.frame = NSRect(x: 0, y: 0, width: textWidth, height: bounds.height)
        label.isHidden = scrolls
        strip.isHidden = !scrolls
        strip.text = label.attributedStringValue
        strip.loop = loop
        strip.needsDisplay = true
        // Подсказка — только когда строка стоит: иначе она лезет на таймер.
        toolTip = scrolls && NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? label.stringValue : nil
        strip.layer?.removeAnimation(forKey: "run")
        fade.removeAllAnimations()
        guard scrolls else {
            layer?.mask = nil
            return
        }
        let solid = NSColor.black.cgColor, clear = NSColor.clear.cgColor
        let resting = [solid, solid, solid, clear]
        let edge = NSNumber(value: Double(Motion.Marquee.fade / bounds.width))
        fade.frame = bounds
        fade.locations = [0, edge, NSNumber(value: 1 - edge.doubleValue), 1]
        fade.colors = resting
        layer?.mask = fade
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let travel = Double(loop / Motion.Marquee.speed)
        let total = Motion.Marquee.pause + travel
        let start = NSNumber(value: Motion.Marquee.pause / total)
        let run = CAKeyframeAnimation(keyPath: "transform.translation.x")
        run.values = [0, 0, -loop]
        run.keyTimes = [0, start, 1]
        run.duration = total
        run.repeatCount = .infinity
        strip.layer?.add(run, forKey: "run")
        // Левый край тает только в пути: в покое первая буква целая.
        let moving = [clear, solid, solid, clear]
        let edges = CAKeyframeAnimation(keyPath: "colors")
        let soft = Motion.Time.fast / total
        edges.values = [resting, resting, moving, moving, resting]
        edges.keyTimes = [0, start, NSNumber(value: start.doubleValue + soft), NSNumber(value: 1 - soft), 1]
        edges.duration = total
        edges.repeatCount = .infinity
        fade.add(edges, forKey: "edges")
    }
}

/// Лента бегущей строки: два прохода текста одной картинкой. Вьюхи
/// внутри обрезки AppKit рисует только в видимой части — уехавший текст
/// обрывался на полуслове (owner 2026-12-19).
private final class MarqueeStrip: NSView {
    var text = NSAttributedString()
    var loop: CGFloat = 0

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.backingScaleFactor ?? 2
        let (text, loop) = (text, loop)
        let image = NSImage(size: bounds.size, flipped: false) { rect in
            // Как в NSTextField: поле 2 pt, строка у верхнего края.
            let y = rect.height - text.size().height
            text.draw(at: NSPoint(x: 2, y: y))
            text.draw(at: NSPoint(x: loop + 2, y: y))
            return true
        }
        layer?.contentsScale = scale
        layer?.contents = image.layerContents(forContentsScale: scale)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Лицо внутри стекла, как PlateContent вкладок: нажатие садится сюда и
/// никогда не тащит окно (owner 2026-12-18).
private final class ToastFace: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init() {
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.pointingHand.set()
    }
}

/// Слова тоста без своего курсора: NSTextField держит I-beam над собой, а
/// рука тоста должна побеждать (owner 2026-12-18).
private final class ToastLabel: NSTextField {
    init(_ text: String) {
        super.init(frame: .zero)
        stringValue = text
        isBordered = false
        drawsBackground = false
        isSelectable = false
        isEditable = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

/// Крестик, как точки вкладок (owner 2026-12-18): символ в image view,
/// заливка ховера, краска secondary → primary.
private final class Xmark: HoverHoldButton {
    static let size: CGFloat = 22

    var dismiss: (() -> Void)?
    private let round = HoverFill(alpha: 0.06)
    private let symbol = NSImageView()

    init() {
        super.init(frame: .zero)
        title = ""
        imagePosition = .noImage
        isBordered = false
        symbol.image = NSImage(
            systemSymbolName: "xmark", accessibilityDescription: L10n.CrashToast.closeTip
        )?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .bold))
        tint()
        toolTip = L10n.CrashToast.closeTip
        setAccessibilityLabel(L10n.CrashToast.closeTip)
        addSubview(round, positioned: .below, relativeTo: nil)
        addSubview(symbol)
        target = self
        action = #selector(tapped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Крест сам отвечает за свои клики: без этого image view выигрывает
    /// hit test и тап проваливается в тост (owner 2026-12-19).
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    @objc private func tapped() { dismiss?() }

    override func layout() {
        super.layout()
        round.frame = bounds
        symbol.frame = bounds
    }

    override func hoverChanged() {
        tint()
        round.show(hovered)
    }

    private func tint() {
        contentTintColor = hovered ? Palette.iconHover : Palette.iconRest
        symbol.contentTintColor = contentTintColor
    }
}
