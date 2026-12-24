import AppKit

/// Palette — semantic system colors of macOS (decision of the owner from
/// 2026-12-11, AGENTS.md §6 p.10): light and dark themes are taken from the
/// system, there are no own hex values. Correspondence "token → system color"
/// and difference from Sketch — docs/DESIGN-SYNC.md (part 3).
public enum Palette {
    public static let windowBG = NSColor.windowBackgroundColor
    public static let contentBG = NSColor.controlBackgroundColor
    public static let paneBorder = NSColor.separatorColor
    public static let divider = NSColor.separatorColor
    public static let dividerStrong = NSColor.separatorColor
    public static let textPrimary = NSColor.labelColor
    /// The stand-in for a glass button while it comes and goes: the look of
    /// the resting glass, since the system's own takes neither fade nor blur.
    /// Light is matched to the owner's recording of the resting glass;
    /// DESIGN-TODO: dark is an estimate.
    /// The plate from the top edge down: at 0, 0.5 and 1 of its height.
    public static let presenceFill = [grey(250, 43), grey(246, 40), grey(249, 42)]
    /// The rim by the angle from the sides (0) to the ends (90 degrees):
    /// dark at the sides, all but gone on the shoulders, then a little back.
    public static let presenceRim: [(degrees: CGFloat, top: NSColor, bottom: NSColor)] = [
        (0, grey(180, 88), grey(180, 88)),
        (15, grey(210, 72), grey(210, 72)),
        (30, grey(216, 68), grey(216, 68)),
        (45, grey(244, 52), grey(226, 52)),
        (90, grey(237, 62), grey(232, 56)),
    ]
    /// DESIGN-TODO: measured on the light theme only; no dark reference.
    public static let presenceHalo = dynamic(light: NSColor(white: 0, alpha: 0.038), dark: .clear)
    public static let presenceShadow = dynamic(light: NSColor(white: 0, alpha: 0.02), dark: NSColor(white: 0, alpha: 0.25))
    private static func grey(_ light: CGFloat, _ dark: CGFloat) -> NSColor {
        dynamic(
            light: NSColor(srgbRed: light / 255, green: light / 255, blue: light / 255, alpha: 1),
            dark: NSColor(srgbRed: dark / 255, green: dark / 255, blue: dark / 255, alpha: 1)
        )
    }
    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }
    /// Sketch «Картинка»: the thin dark line just outside the image (#121212).
    /// On white it is a faint line (owner 2026-12-13).
    public static let imageHair = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255, alpha: 1)
            : NSColor(white: 0, alpha: 0.1)
    }
    /// The light rim inside the image edge: the space plate's rim at its mean,
    /// (27 + 11 + 8) / 3 % of white (owner 2026-12-13).
    /// Behind a picture with see-through parts (owner 2026-12-13).
    public static let imageBacking = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0.23, alpha: 1)
            : NSColor(white: 0.93, alpha: 1)
    }
    public static let imageRim = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.15)
    public static let textTitle = NSColor.labelColor
    public static let textSecondary = NSColor.tertiaryLabelColor
    /// Sketch: placeholder "Type new task" (7C85A125, `#8a8a8a`).
    public static let textPlaceholder = NSColor.placeholderTextColor
    public static let handle = NSColor.tertiaryLabelColor
    /// Nesting connector: the system separator (Sketch `#262626` in dark).
    /// It is translucent, and consecutive child connectors share their
    /// vertical segment, so drawn as-is they double-darken (owner
    /// 2026-12-11: «сделай непрозрачной, некрасиво наслаивается»). Draw it
    /// through `opaqueTreeLine(over:)`, which composites it with the board
    /// background once and returns an opaque color.
    public static let treeLine = NSColor.separatorColor

    /// `treeLine` composited over `background` in the current appearance.
    /// Call inside `performAsCurrentDrawingAppearance` (a drawing method) so
    /// the dynamic system colors resolve for the right theme.
    public static func opaqueTreeLine(over background: NSColor = contentBG) -> NSColor {
        guard let foreground = treeLine.usingColorSpace(.sRGB),
              let backdrop = background.usingColorSpace(.sRGB)
        else { return treeLine }
        let alpha = foreground.alphaComponent
        return NSColor(
            srgbRed: foreground.redComponent * alpha + backdrop.redComponent * (1 - alpha),
            green: foreground.greenComponent * alpha + backdrop.greenComponent * (1 - alpha),
            blue: foreground.blueComponent * alpha + backdrop.blueComponent * (1 - alpha),
            alpha: 1
        )
    }
    /// The one accent of the app: the system's, or the one picked in settings.
    public static var accent: NSColor { spaceAccent ?? AccentChoice.current.color }
    /// The open space's own colour, when it paints the accent.
    public nonisolated(unsafe) static var spaceAccent: NSColor?
    public static var checkboxOn: NSColor { accent }
    /// Checkmark on a filled checkbox — as in the system checkbox (white).
    public static let checkmark = NSColor.alternateSelectedControlTextColor
    /// Interior of an unchecked checkbox. Owner 2026-12-18: the fill works
    /// on transparency only — a translucent ink, so the selection plate
    /// (and any ground) shows through the box. The neutral shade is kept:
    /// 0.095 white over the dark column `#1E1E1E` composites to the old
    /// `#333333`; 0.095 black over the near-white column composites to the
    /// old `#E6E6E6`. History: 2026-12-12 it was the one owner-approved
    /// opaque custom color (dark `#333333` / light `#E6E6E6`); on white
    /// selection plates the opaque grey read dead, so the owner moved it
    /// to alpha. `Type new task`'s placeholder stays fill-less.
    public static let checkboxOffFill = ink(0.095)
    /// Live Sketch: both Active/False and Inactive/False use `#4D4D4D`
    /// (1.5 Inside), so both borders map to the same system color.
    /// A half-point frame, barely there, as in the owner's picture
    /// (2026-12-13); the empty row's box has no fill, so its frame is a
    /// little stronger to be seen at all.
    public static let checkboxOffBorder = ink(0.08)
    public static let checkboxInactiveBorder = ink(0.18)
    /// The light rim round a filled box.
    public static let checkboxOnRim = NSColor.white.withAlphaComponent(0.2)

    private static func ink(_ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) {
            NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 1 : 0, alpha: alpha)
        }
    }
    public static let dragCardBG = NSColor.controlBackgroundColor
    public static let dragCardBorder = NSColor.separatorColor
    public static let dropPreviewBG = NSColor.quaternarySystemFill
    /// Flat fill of round header buttons (Sketch `#333333` ≈ systemFill in dark).
    public static let capsuleFill = NSColor.systemFill
    /// Glyphs inside the glass capsules (Sketch: text_primary @ 60 %).
    public static let glyphPrimary60 = NSColor.secondaryLabelColor
    /// The pomodoro chevron (Sketch: text_primary @ 30 %).
    public static let glyphPrimary30 = NSColor.tertiaryLabelColor
    /// Header button glyphs (phase 4d, owner 2026-12-12: «на тон светлее» —
    /// secondary → label, tertiary → secondary). The inspector keeps
    /// `glyphPrimary60`.
    public static let headerGlyph = NSColor.labelColor
    /// The 🍅 chevron — one tone lighter as well (owner 2026-12-12).
    public static let headerGlyphMuted = NSColor.secondaryLabelColor
    /// A bare icon button (no glass, no fill of its own): at rest and under
    /// the pointer. Glass buttons take `headerGlyph`.
    public static let iconRest = NSColor.secondaryLabelColor
    public static let iconHover = NSColor.labelColor
}

/// Geometry from `design/tokens.md` §3–§6.
public enum Layout {
    /// Owner decision (AGENTS.md §1): default 1280 × 800, minimum 800 × 600.
    public static let windowWidth: CGFloat = 1280
    public static let windowHeight: CGFloat = 800
    /// The first-run window, smaller than the design one (owner 2026-12-15);
    /// from the second launch the remembered frame stands.
    public static let windowFirstWidth: CGFloat = 1080
    public static let windowFirstHeight: CGFloat = 700
    /// DESIGN-TODO: the sketch does not specify a minimum window size.
    public static let windowMinWidth: CGFloat = 800
    public static let windowMinHeight: CGFloat = 600
    public static let windowRadius: CGFloat = 16

    public static let titlebarHeight: CGFloat = 52
    public static let headerHeight: CGFloat = 44
    public static let columnHeaderHeight: CGFloat = 44
    /// The strip under the columns that holds the timer (owner 2026-12-12).
    public static let columnFooterHeight: CGFloat = 52
    public static let columnMinWidth: CGFloat = 300
    public static let paneWidth: CGFloat = 400
    /// Owner decision (2026-12-11): the pane drags between 350 and 600 pt
    /// (владелец: «минимум 350, максимум 600»); AGENTS.md §1.
    public static let paneMinWidth: CGFloat = 350
    public static let paneMaxWidth: CGFloat = 600
    public static let paneBottomBarHeight: CGFloat = 52

    public static let trafficLightLeft: CGFloat = 18
    public static let trafficLightCenterY: CGFloat = 26
    public static let trafficLightSize: CGFloat = 14
    public static let trafficLightGap: CGFloat = 9

    public static let titleLeft: CGFloat = 24
    public static let titleWidth: CGFloat = 197
    public static let titleGap: CGFloat = 16
    public static let headerButtonTop: CGFloat = 6
    public static let headerPlayLeft: CGFloat = 237
    public static let headerPomodoroLeft: CGFloat = 281
    public static let headerButtonHeight: CGFloat = 36
    public static let playWidth: CGFloat = 36
    public static let pomodoroWidth: CGFloat = 58
    /// Owner 2026-12-22: neighbouring buttons that form one group sit 6 pt
    /// apart. Outer edges keep the wider window rhythm (`toolbarSpacing`).
    public static let buttonGap: CGFloat = 6

    public static let titlebarItemTop: CGFloat = 8
    public static let titlebarItemSize: CGFloat = 36
    /// Owner rule 2026-12-13: 8 pt between unlike neighbouring elements of
    /// the right toolbar (button ↔ separator) and from an end button to the
    /// window's or pane's edge — top and bottom included. Groups of buttons
    /// use the tighter `buttonGap` above.
    /// One token for the whole bar. The «?» lives in the same layout as the
    /// rest (its own inset of 2026-12-12 is gone).
    public static let toolbarSpacing: CGFloat = 8

    public static let columnHeaderPadX: CGFloat = 24
    public static let columnIconBox: CGFloat = 16
    /// The gap after an icon: text after a checkbox in a row, and the
    /// column's title after its sign — one token (owner 2026-12-19).
    public static let iconTextGap: CGFloat = 10

    public static let listPadX: CGFloat = 12
    /// Sketch: первый ряд на y=8 в Stack 2 (E23DAE5F) внутри Scroll View —
    /// верхний отступ списка 8 (было 12 до правки 2026-12-11).
    /// 2026-12-12: «py можно сильно больше у колонки» — 24, then «давай 20».
    /// The tokens here and on the page are picked so the gaps between
    /// visible edges come out on the 2/4/8 grid (owner 2026-12-23).
    public static let listPadY: CGFloat = 19
    public static let listInnerPadX: CGFloat = 4
    public static let rowGap: CGFloat = 4
    public static let rowPadX: CGFloat = 8
    /// Sketch: Stack 3 ряда на y=8 (Basic 6C325A2F 276×40 = 8+24+8).
    public static let rowPadY: CGFloat = 8
    public static let checkboxSize: CGFloat = 16
    /// The page title's box and its gap: a board row's 16 and 10 at 15 pt,
    /// grown to the title's 22 (owner 2026-12-22).
    public static let titleCheckboxSize: CGFloat = 24
    /// The big checkbox of an open task's page (owner 2026-12-23).
    public static let pageCheckboxSize: CGFloat = 24
    /// Rounded as a row's box is, for its size.
    public static let pageCheckboxRadius = rowCheckboxRadius * pageCheckboxSize / rowCheckboxSize
    /// From that box to the title; with the letter's own bearing it reads as
    /// 12 (owner 2026-12-23).
    public static let pageTitleGap: CGFloat = 10
    public static let checkboxRadius: CGFloat = 5
    /// A row's box on the board and among a page's subtasks, one step up the
    /// scale 16 · 18 · 28 (owner 2026-12-23), and the gap to its words.
    public static let rowCheckboxSize: CGFloat = 18
    public static let rowCheckboxRadius: CGFloat = 5
    public static let rowCheckboxGap: CGFloat = 10
    /// The page's big box, and the space's plate as big: a touch squarer than
    /// the small one grown would be (owner 2026-12-22).
    public static let titleCheckboxRadius: CGFloat = 6
    /// Рамка чекбокса 1 pt Inside (owner 2026-12-13).
    public static let checkboxBorderWidth: CGFloat = 0.5
    public static let checkboxBareBorderWidth: CGFloat = 1
    public static let rowTextGap: CGFloat = 8
    /// A subtask's box stands where its parent's words start (owner
    /// 2026-12-23: the two were off one line).
    public static let nestingStep = rowCheckboxSize + rowCheckboxGap
    /// Единый зазор между всеми соседними строками списка: карточка→карточка,
    /// родитель→первая подзадача, подзадача→подзадача — одинаковый (владелец
    /// 2026-12-12: «давай 8 попробуем», затем «между основными тоже нужно
    /// делать 8. между всеми», после просмотра демо — «давай 12 везде да»).
    /// Отклонение от Sketch: в макете между карточками rowPadY 8 + rowGap 4
    /// + rowPadY 8 = 20; решение владельца перекрывает макет.
    /// 2026-12-12 later: «дай больше py и gap между задачами» — 16, then
    /// «gap чуть чуть больше» — 20.
    public static let rowSpacing: CGFloat = 20
    /// Sketch Check States → Image: the images sit under the text after a gap
    /// of 10 in a stack with 4 pt padding top and bottom (64 high). Owner
    /// 2026-12-20: 8, so the picture stands 12 under the text's line.
    public static let imageGap: CGFloat = 8
    /// A picture or video in the note that was never resized is at most this
    /// high (owner 2026-12-19: a tall narrow one was huge).
    public static let mediaMaxHeight: CGFloat = 360
    /// The play button on a video, as a glass button of the toolbar.
    public static let playButtonSide: CGFloat = 20
    public static let playGlyphSize: CGFloat = 12
    /// The note player (owner 2026-12-21): glass buttons as in the toolbar
    /// but 24 pt, floating over the video without a plate; the rest has no
    /// Sketch.
    // DESIGN-TODO: no Sketch for the player controls; the gaps and glyph
    // sizes are quiet stand-ins, not mock values.
    public static let notePlayerButtonSide: CGFloat = 24
    public static let notePlayerButtonGlyph: CGFloat = 11
    public static let notePlayerSpeedGlyph: CGFloat = 12
    public static let notePlayerTimeGlyph: CGFloat = 10
    public static let notePlayerBarInset: CGFloat = 8
    /// The duration stamps sit a little further from the edges than the
    /// round buttons (owner 2026-12-21).
    public static let notePlayerTimeInset: CGFloat = 12
    public static let notePlayerBottomInset: CGFloat = 4
    public static let notePlayerBarGap: CGFloat = 4
    /// A player narrower or lower than this shows only play and the progress
    /// bar (owner 2026-12-23); the rest slides out of the way.
    public static let notePlayerCompactWidth: CGFloat = 200
    public static let notePlayerCompactHeight: CGFloat = 110
    /// The blur under the player's bars fades out over this height past the
    /// bar (owner 2026-12-22: progressive blur under both).
    public static let notePlayerBlurFade: CGFloat = 36
    /// The speed's button hugs its longest label ("0.5×"), so it does not
    /// jump when the speed changes (owner 2026-12-23).
    public static let notePlayerSpeedWidth: CGFloat = 36
    /// The full-screen window's controls are a size up, its scrub stands well
    /// off the bottom edge, and play is big enough to find (owner 2026-12-23).
    public static let notePlayerFullscreenScale: CGFloat = 1.5
    public static let notePlayerFullscreenBottomInset: CGFloat = 36
    public static let notePlayerFullscreenPlaySide: CGFloat = 72
    /// In the note, play grows with the player as in the system's PiP:
    /// a share of its short side between two limits.
    public static let notePlayShare: CGFloat = 0.22
    public static let notePlayMaxSide: CGFloat = 56
    /// The resize handle is white on a dark picture, black on a light one:
    /// white turns black above `handleToneHigh`, black turns white below
    /// `handleToneLow`; between them it keeps its colour (no blinking).
    public static let handleToneLow: CGFloat = 0.42
    public static let handleToneHigh: CGFloat = 0.58
    public static let notePlayerTrackGap: CGFloat = 10
    /// In the note editor the play button is the toolbar's glass button, at
    /// its size (owner 2026-12-21); the column keeps `playButtonSide`.
    public static let notePlayButtonSide: CGFloat = titlebarItemSize
    public static let notePlayGlyphSize: CGFloat = Typography.toolbarPaneIconSize
    /// A triangle centred by its box looks pushed to the left.
    public static let playGlyphNudge: CGFloat = 1
    /// The grid a pull on the handle steps along, as Notion's resizer does
    /// (read from its app, 2026-12-19): 48 pt, and 12 pt under 144.
    public static let mediaStep: CGFloat = 48
    public static let mediaFineStep: CGFloat = 12
    public static let mediaFineBelow: CGFloat = 144
    public static let imageMinPull: CGFloat = 36
    public static let videoMinPull: CGFloat = 96
    /// Stored for «as wide as the note», however wide that is.
    public static let mediaFullWidth: CGFloat = 10_000
    public static let imageStackPad: CGFloat = 4
    /// Every task picture is inscribed in a circle of this diameter.
    public static let imageCircleDiameter: CGFloat = 76
    /// Owner 2026-12-19: a very wide picture is never a flat strip — it is
    /// at least this high, its sides cropped. A 16:9 one is not touched.
    public static let imageMinHeight: CGFloat = 36
    /// Owner 2026-12-19: «делай у всех 8» — same radius for single images
    /// and stacks (was 12 for a single one).
    public static let imageRadius: CGFloat = 8
    /// Sketch «Картинка» (2026-12-12): three borders, bottom to top — 2 pt
    /// Outside (3 since 2026-12-12) in the window fill (#1e1e1e), 0.5 pt Outside #121212, 1 pt
    /// Inside white 25% (#ffffff40); all Normal blend.
    public static let imageBorderWidth: CGFloat = 3
    public static let imageHairWidth: CGFloat = 0.5
    public static let imageRimWidth: CGFloat = 0.5
    /// Sketch Image Copy: three and more images as a stack of 82×40, radius 8,
    /// front one straight, the others turned +6° and −5°.
    public static let imageStackRadius: CGFloat = 8
    /// Sketch: линия дерева на x=20 от края ряда (Path AB20B530: x=7.5+0.5
    /// в контейнере на x=12) — центр чекбокса родительского уровня.
    public static let treeLineXFromRow: CGFloat = 20
    /// Sketch: линия дерева 1 px, Center (Path AB20B530).
    public static let treeLineWidth: CGFloat = 1

    /// The board's lines, between the columns and under their head (owner
    /// 2026-12-23); `Hairline` never goes below a pixel.
    public static let hairline: CGFloat = 0.5
    public static let divider: CGFloat = 1

    public static let cardRadius: CGFloat = 14

    /// Detail pane, pane-local (the pane starts at window x = width − 400).
    /// The page stands on two upright lines, taken from the bar's column sign
    /// and name (owner 2026-12-22): the middle of every sign — checkbox,
    /// property, bullet — and, a step on, the first letter of every line.
    /// Here is the left edge of a 16 pt sign; plain text starts there too.
    public static let paneContentX: CGFloat = 18
    public static let paneTextStep: CGFloat = 23
    /// The task's name and its big checkbox from the same edge: the side pane
    /// keeps the places a note window takes from its lights (owner 2026-12-23).
    public static let paneTitleStep: CGFloat = paneBoxLead + pageCheckboxSize + pageTitleGap
    public static let paneBoxLead: CGFloat = 1
    /// The blank a letter carries on its left: taken off where words stand by
    /// a drawn edge.
    public static let letterBearing: CGFloat = 1
    /// The air under the properties, before the note.
    public static let panePropsTail: CGFloat = 21.5
    public static let paneContentTop: CGFloat = 12
    /// The page column: at most this wide, centred in a wider note window; in
    /// the pane it stays under the bar's sign.
    public static let paneContentMaxWidth: CGFloat = 480
    /// Gap between the pane titlebar buttons (8…44) and the detail content
    /// (64): derived from the mock, independent of the native titlebar height.
    public static let paneTitlebarClearance: CGFloat = 20
    public static let paneTitleWidth: CGFloat = 352
    public static let paneTitleHeight: CGFloat = 84
    public static let paneSectionHeight: CGFloat = 54
    public static let paneSectionDividerX: CGFloat = 87
    public static let paneSectionDividerWidth: CGFloat = 279
    public static let paneSubtaskListTop: CGFloat = 16
    public static let paneSubtaskIndent: CGFloat = 3
    public static let paneSubtaskRowHeight: CGFloat = 22
}

/// Typography from `design/tokens.md` §2.
public enum Typography {
    public static let appTitleSize: CGFloat = 34
    public static let appTitleLineHeight: CGFloat = 41
    public static let appTitleWeight: NSFont.Weight = .bold

    /// Sketch 2026-12-11: тексты задач 15 pt / lh 24 (07134F0B, AA6A30A3 —
    /// Subheadline из shared-стиля «Apple iOS 27 UI Kit»; fontSize через
    /// API не читается, размер по имени стиля). Прежнее 14/20 мерилось по
    /// устаревшему PNG.
    public static let taskSize: CGFloat = 15
    public static let taskLineHeight: CGFloat = 24
    /// A task's line on the board (owner 2026-12-24: a little tighter); a
    /// note keeps the editor's `taskLineHeight`.
    public static let boardLineHeight: CGFloat = 22

    /// Sketch: Title Copy (F4499DA3) 15 pt / lh 20, `#ffffff40`.
    public static let columnTitleSize: CGFloat = 15
    /// A page's name in the bar's row, over the columns' names in rank.
    public static let pageTitleSize: CGFloat = 17
    public static let columnTitleLineHeight: CGFloat = 24

    /// Sketch: плейсхолдер «Type new task» (7C85A125) 15 pt / lh 24.
    public static let placeholderSize: CGFloat = 15
    public static let placeholderLineHeight: CGFloat = 24

    public static let detailTitleSize: CGFloat = 22
    public static let detailTitleLineHeight: CGFloat = 28
    /// The names and values of a task's properties (owner 2026-12-22: smaller).
    public static let propSize: CGFloat = 13

    public static let detailSectionSize: CGFloat = 15
    public static let detailSectionLineHeight: CGFloat = 22

    public static let detailTaskSize: CGFloat = 15
    public static let detailTaskLineHeight: CGFloat = 22

    /// Глиф чекбокса — нативный SF Symbol `checkmark` (`tokens.md` §2,
    /// рамка 14×14 в (1,1) у 16×16). Sketch: чернила глифа 10×9.5 pt;
    /// weight **medium** задал владелец (2026-12-12 — в Sketch вес слоя не
    /// читается). Point size 11 даёт чернила 9.5×9.4 — как прежний PUA-рендер
    /// и в пределах 1 px @2x от Sketch (12 pt давало бы 10.4×10.25).
    public static let checkmarkSymbolSize: CGFloat = 11
    /// Native toolbar icons for the 36 × 36 glass capsules: the same SF
    /// Symbols as the PUA code points in `tokens.md` §2, drawn through
    /// `NSImage(systemSymbolName:)` at regular weight. Measured on macOS 27
    /// (Reminders titlebar, same 36 pt glass circles: magnifier ink
    /// 16 × 16.5, sidebar 19.5 × 15; play in an NSToolbar item 14.5 × 16.5).
    /// The point sizes below reproduce those ink boxes. PUA *text* glyphs
    /// carry the heavier text-style design (owner 2026-12-11: «иконки в
    /// тулбаре жирнее чем нативные»), so the toolbar takes the native path.
    public static let toolbarSearchIconSize: CGFloat = 17
    public static let toolbarPlayIconSize: CGFloat = 20
    public static let toolbarPaneIconSize: CGFloat = 17
    public static let toolbarCloseIconSize: CGFloat = 17.5
    /// The mock's 8 pt `chevron.down`, now the native SF Symbol
    /// (`NSImage(systemSymbolName:)`). Weight **semibold** задал владелец
    /// (2026-12-12 — в Sketch вес слоя не читается). Чернила 7×4.1 pt —
    /// в пределах 1 px @2x от прежних PUA (6.5×3.7) и системного шеврона.
    public static let chevronSize: CGFloat = 8
    public static let pomodoroSize: CGFloat = 15
    /// Column header icons: native SF Symbols (`tokens.md` §2: tray, hammer,
    /// eyes; «Готово» — `checkmark.circle`, решение владельца) instead of
    /// PUA text (owner 2026-12-12: «Переведи все иконки с PUA-кодпоинтов на
    /// нативные SF Symbols»). Point size 15 — из `tokens.md` §2; weight
    /// **regular** — из имени shared-стиля слоёв «08 Subheadline/1 Default»
    /// (вариант Default = Regular; fontWeight через Sketch API не читается).
    /// Чернила @15 regular: tray 17.25×12.5, hammer 18×18.5, eyes 17.9×14,
    /// circle 15×15 — против прежних PUA 17×12.5 / 18.5×17.5 / 17×13
    /// (hammer/eyes выше на 1 pt — отклонение зафиксировано в отчёте).
    public static let columnIconSymbolSize: CGFloat = 15
    /// Every header icon is a 15 pt glyph in a 16 × 16 box. The label's ink
    /// sits below the line box centre (AppKit pins single-line text low), so
    /// the title is lifted by this one amount to share the icon's centre line
    /// (owner 2026-12-11: «лейбл колонки сдвинут ниже центра, центрируй его
    /// с иконкой по Y»). The header is a plain (unflipped) `NSView`, so a
    /// larger frame y moves the title up.
    public static let columnTitleInkLift: CGFloat = 2.5
}

/// Interface strings, verbatim from the Sketch mock. Column titles live in
/// `ColumnId.presentations` — the column template — not here.
public enum Strings {
    public static var appTitle: String { L10n.App.title }
    public static var subtasks: String { L10n.Column.subtasks }
}

/// SF Symbol names. The glyphs are the system font's symbols, never bundled art.
public enum SymbolName {
    public static let tray = "tray"
    public static let hammer = "hammer"
    public static let eyes = "eyes"
    public static let checkmark = "checkmark"
    /// DESIGN-TODO: the fourth column icon is not in the sketch; the owner
    /// chose «чекбокс в кружке» (2026-12-11) and confirmed the
    /// `checkmark.circle` name in the conversion task (2026-12-12).
    public static let checkmarkCircle = "checkmark.circle"
    public static let magnifyingglass = "magnifyingglass"
    public static let playFill = "play.fill"
    public static let pauseFill = "pause.fill" // phase 4c: the running state (DESIGN-TODO)
    /// Phase 4d (owner 2026-12-12): while the pomodoro runs, its own header
    /// button shows cancel (stop) instead of the pause. DESIGN-TODO: the
    /// «идёт»/«пауза»/«стоп» states of the header buttons are not in the
    /// sketch; SF Symbols are the temporary stand-in, like play/pause.
    public static let stopFill = "stop.fill"
    public static let chevronDown = "chevron.down"
    public static let xmark = "xmark"
    public static let speakerOn = "speaker.wave.2.fill"
    public static let speakerOff = "speaker.slash.fill"
    public static let fullscreenOn = "arrow.up.left.and.arrow.down.right"
    public static let fullscreenOff = "arrow.down.right.and.arrow.up.left"
    public static let sidebar = "sidebar.left"
    /// The pomodoro glyph in the Sketch mock is the Apple Color Emoji.
    public static let tomato = "🍅"
}

/// Line spacing that turns the system font's natural leading into the
/// exact line height from the design.
public func designLineSpacing(size: CGFloat, lineHeight: CGFloat) -> CGFloat {
    let font = NSFont.systemFont(ofSize: size)
    let natural = font.ascender - font.descender + font.leading
    return max(0, lineHeight - natural)
}

public enum AccentChoice: String, CaseIterable, Sendable {
    case system, blue, purple, pink, red, orange, yellow, green, graphite

    public static let key = "cherry.accent"
    public static var current: AccentChoice {
        UserDefaults.standard.string(forKey: key).flatMap(AccentChoice.init) ?? .system
    }

    public var color: NSColor {
        switch self {
        case .system: .controlAccentColor
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .pink: .systemPink
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .graphite: .systemGray
        }
    }

    public var title: String {
        switch self {
        case .system: L10n.Accent.system
        case .blue: L10n.Accent.blue
        case .purple: L10n.Accent.purple
        case .pink: L10n.Accent.pink
        case .red: L10n.Accent.red
        case .orange: L10n.Accent.orange
        case .yellow: L10n.Accent.yellow
        case .green: L10n.Accent.green
        case .graphite: L10n.Accent.graphite
        }
    }
}
