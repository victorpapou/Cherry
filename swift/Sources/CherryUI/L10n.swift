import Foundation
import YattFFIBindings

/// The app's words: a thin wrapper over the core's Fluent files — the one
/// place for every platform (owner 2026-12-18). The locale follows the
/// system's preference; unknown locales land on the English floor there.
/// Lives in CherryUI so both the shared tokens and the app can ask.
/// The language the app speaks: the system's, or held (owner 2026-12-18).
/// Applies from the next launch — the words sit in built menus and labels.
public enum AppLanguage: String, CaseIterable {
    case system, russian, english

    public static let key = "cherry.language"
    public static var current: AppLanguage {
        UserDefaults.standard.string(forKey: key).flatMap(AppLanguage.init) ?? .system
    }

    /// The languages keep their own names, as macOS does (Русский stays
    /// «Русский» in English) and carry their flags (owner 2026-12-18);
    /// only the system's line is localized.
    public var title: String {
        switch self {
        case .system: L10n.Language.system
        case .russian: "Русский"
        case .english: "English"
        }
    }

    /// The flag before the name in the menu (owner 2026-12-18): the globe
    /// for the system's line.
    public var flag: String {
        switch self {
        case .system: "🌐"
        case .russian: "🇷🇺"
        case .english: "🇬🇧"
        }
    }
}

public enum L10n {
    /// The language the words come in: the app's own choice first, the
    /// system's when it follows.
    public static var locale: String {
        switch AppLanguage.current {
        case .russian: "ru"
        case .english: "en"
        case .system: systemLocale
        }
    }

    /// The system's own language, Russian or not (English is the floor).
    static var systemLocale: String {
        Locale.preferredLanguages.first
            .map { Locale(identifier: $0).language.languageCode?.identifier ?? "" } == "ru"
            ? "ru" : "en"
    }

    /// The word by its key; a typo shows the key itself, never a blank.
    public static func text(_ key: String) -> String {
        l10nText(key: key, locale: locale)
    }

    /// The word with `{ $name }` placeholders filled (owner 2026-12-18).
    public static func text(_ key: String, _ args: [String: String]) -> String {
        l10nTextArgs(key: key, locale: locale, args: args)
    }

    /// The crash toast (owner 2026-12-18).
    public enum Telemetry {
        public static var setting: String { L10n.text("telemetry-setting") }
    }

    public enum CrashToast {
        public static var message: String { L10n.text("crash-toast-message") }
        public static var closeTip: String { L10n.text("crash-toast-close-tip") }
        public static var sendTip: String { L10n.text("crash-toast-send-tip") }
        /// The card's action buttons (owner 2026-12-19).
        public static var send: String { L10n.text("crash-toast-send") }
        public static var later: String { L10n.text("crash-toast-later") }
        /// The letter's first line (owner 2026-12-18).
        public static var mailBody: String { L10n.text("crash-mail-body") }
    }

    /// The language choice (settings, general page).
    public enum Language {
        public static var system: String { L10n.text("language-system") }
    }

    /// The menu bar (AppDelegate).
    public enum Menu {
        public static var about: String { L10n.text("menu-about") }
        public static var checkUpdates: String { L10n.text("menu-check-updates") }
        public static var settings: String { L10n.text("menu-settings") }
        public static var quit: String { L10n.text("menu-quit") }
        public static var edit: String { L10n.text("menu-edit") }
        public static var undo: String { L10n.text("menu-undo") }
        public static var redo: String { L10n.text("menu-redo") }
        public static var cut: String { L10n.text("menu-cut") }
        public static var copyItem: String { L10n.text("menu-copy-item") }
        public static var paste: String { L10n.text("menu-paste") }
        public static var selectAll: String { L10n.text("menu-select-all") }
        public static var view: String { L10n.text("menu-view") }
        public static var taskPanel: String { L10n.text("menu-task-panel") }
        public static var fullscreen: String { L10n.text("menu-fullscreen") }
        public static var task: String { L10n.text("menu-task") }
        public static var duplicate: String { L10n.text("menu-duplicate") }
        public static var timeLog: String { L10n.text("menu-time-log") }
        public static var window: String { L10n.text("menu-window") }
        public static var minimize: String { L10n.text("menu-minimize") }
        public static var zoom: String { L10n.text("menu-zoom") }
        public static var close: String { L10n.text("menu-close") }
    }

    /// The task's context menu.
    public enum Slash {
        public static var text: String { L10n.text("slash-text") }
        public static var subheading: String { L10n.text("slash-subheading") }
        public static var bullet: String { L10n.text("slash-bullet") }
        public static var number: String { L10n.text("slash-number") }
        public static var todo: String { L10n.text("slash-todo") }
        public static var divider: String { L10n.text("slash-divider") }
        public static var table: String { L10n.text("slash-table") }
    }

    public enum Table {
        public static var add: String { L10n.text("table-add") }
        public static var addRow: String { L10n.text("table-add-row") }
        public static var addColumn: String { L10n.text("table-add-column") }
        public static var deleteRow: String { L10n.text("table-delete-row") }
        public static var deleteColumn: String { L10n.text("table-delete-column") }
        public static var delete: String { L10n.text("table-delete") }
        public static var addRowAbove: String { L10n.text("table-add-row-above") }
        public static var addColumnLeft: String { L10n.text("table-add-column-left") }
        public static var duplicate: String { L10n.text("table-duplicate") }
        public static var clear: String { L10n.text("table-clear") }
        public static var rowMenu: String { L10n.text("table-row") }
        public static var columnMenu: String { L10n.text("table-column") }
    }

    public enum TaskMenu {
        public static var autoMove: String { L10n.text("taskmenu-auto-move") }
        public static var markDone: String { L10n.text("taskmenu-mark-done") }
        public static var indent: String { L10n.text("taskmenu-indent") }
        public static var outdent: String { L10n.text("taskmenu-outdent") }
        public static var moveTo: String { L10n.text("taskmenu-move-to") }
        public static var movePrev: String { L10n.text("taskmenu-move-prev") }
        public static var moveNext: String { L10n.text("taskmenu-move-next") }
        public static var addPicture: String { L10n.text("taskmenu-add-picture") }
        public static var delete: String { L10n.text("taskmenu-delete") }
        public static var moveToSpace: String { L10n.text("taskmenu-move-to-space") }
    }

    /// A column's header menu.
    public enum ColumnMenu {
        public static var rename: String { L10n.text("columnmenu-rename") }
        public static var icon: String { L10n.text("columnmenu-icon") }
        public static var doneGoes: String { L10n.text("columnmenu-done-goes") }
        public static var countTime: String { L10n.text("columnmenu-count-time") }
        public static var moveLeft: String { L10n.text("columnmenu-move-left") }
        public static var moveRight: String { L10n.text("columnmenu-move-right") }
        public static var add: String { L10n.text("columnmenu-add") }
        public static var remove: String { L10n.text("columnmenu-remove") }
        public static var newColumn: String { L10n.text("columnmenu-new") }
        public static func removeQuestion(_ name: String) -> String {
            L10n.text("columnmenu-remove-question", ["name": name])
        }
        public static var removeMoves: String { L10n.text("columnmenu-remove-moves") }
        public static var removeTimer: String { L10n.text("columnmenu-remove-timer") }
        public static var placeholder: String { L10n.text("space-name-placeholder") }
    }

    /// The window's standard chrome.
    public enum Chrome {
        public static var help: String { L10n.text("help-title") }
        public static var checkUpdates: String { L10n.text("help-check-updates") }
        public static var openOwnWindow: String { L10n.text("help-open-own-window") }
        public static var openInSidebar: String { L10n.text("help-open-in-sidebar") }
        public static var previousTask: String { L10n.text("pane-previous-task") }
        public static var nextTask: String { L10n.text("pane-next-task") }
    }

    /// Spaces: tabs, sheets, colours.
    public enum Sidebar {
        public static var title: String { L10n.text("menu-sidebar") }
        public static var place: String { L10n.text("spaces-place") }
        public static var placeTop: String { L10n.text("spaces-place-top") }
        public static var placeLeft: String { L10n.text("spaces-place-left") }
        /// The section's name, for now (owner 2026-12-23): one word with the
        /// settings' section.
        public static var spaces: String { L10n.text("settings-section-spaces") }
        public static var settings: String { L10n.text("sidebar-settings") }
        public static var archive: String { L10n.text("sidebar-archive") }
        public static var archiveEmpty: String { L10n.text("sidebar-archive-empty") }
        public static var archiveNothing: String { L10n.text("sidebar-archive-nothing") }
    }

    public enum Archive {
        public static var filter: String { L10n.text("archive-filter") }
        public static var filterOn: String { L10n.text("archive-filter-on") }
        public static var spaces: String { L10n.text("archive-filter-spaces") }
        public static var tasks: String { L10n.text("archive-filter-tasks") }
        public static var open: String { L10n.text("archive-filter-open") }
        public static var done: String { L10n.text("archive-filter-done") }
        public static var noted: String { L10n.text("archive-filter-noted") }
        public static var reset: String { L10n.text("archive-filter-reset") }
    }

    public enum Space {
        public static var new: String { L10n.text("space-new") }
        public static var dialog: String { L10n.text("space-dialog") }
        public static var placeholder: String { L10n.text("space-name-placeholder") }
        public static func removeQuestion(_ name: String) -> String {
            L10n.text("space-remove-question", ["name": name])
        }
        public static var removeWarning: String { L10n.text("space-remove-warning") }
        public static var actions: String { L10n.text("space-actions") }
        public static var style: String { L10n.text("space-style") }
        public static var agentWorking: String { L10n.text("space-agent-working") }
        public static var names: [String] {
            ["color-gray", "color-blue", "color-green", "color-orange", "color-red", "color-purple"]
                .map(L10n.text)
        }
    }

    /// Columns' default titles (the static presentations).
    /// The task line's own words.
    public enum Task {
        public static var placeholder: String { L10n.text("task-placeholder") }
    }

    public enum Column {
        public static var backlog: String { L10n.text("column-backlog") }
        public static var inProgress: String { L10n.text("column-in-progress") }
        public static var review: String { L10n.text("column-review") }
        public static var done: String { L10n.text("column-done") }
        public static var iconColumn: String { L10n.text("column-icon-column") }
        public static var sweepDone: String { L10n.text("column-sweep-done") }
        public static var subtasks: String { L10n.text("subtasks") }
        public static var addSubtask: String { L10n.text("add-subtask") }
        public static var foldSubtasks: String { L10n.text("fold-subtasks") }
        public static var unfoldSubtasks: String { L10n.text("unfold-subtasks") }
        public static var placeholder: String { L10n.text("column-placeholder") }
    }

    /// The app's own words (CherryUI tokens).
    public enum App {
        public static var title: String { L10n.text("app-title") }
    }

    /// Accent and theme names.
    public enum Accent {
        public static var system: String { L10n.text("accent-system") }
        public static var blue: String { L10n.text("accent-blue") }
        public static var purple: String { L10n.text("accent-purple") }
        public static var pink: String { L10n.text("accent-pink") }
        public static var red: String { L10n.text("accent-red") }
        public static var orange: String { L10n.text("accent-orange") }
        public static var yellow: String { L10n.text("accent-yellow") }
        public static var green: String { L10n.text("accent-green") }
        public static var graphite: String { L10n.text("accent-graphite") }
    }

    public enum Theme {
        public static var system: String { L10n.text("theme-system") }
        public static var light: String { L10n.text("theme-light") }
        public static var dark: String { L10n.text("theme-dark") }
    }

    /// Tree styles (settings, board page).
    public enum Tree {
        public static var corner: String { L10n.text("tree-corner") }
        public static var lines: String { L10n.text("tree-lines") }
        public static var dots: String { L10n.text("tree-dots") }
        public static var elbows: String { L10n.text("tree-elbows") }
        public static var none: String { L10n.text("tree-none") }
    }

    /// The settings window.
    public enum Settings {
        public static var windowTitle: String { L10n.text("settings-window-title") }
        public static var pageGeneral: String { L10n.text("settings-page-general") }
        public static var pagePomodoro: String { L10n.text("settings-page-pomodoro") }
        public static var pageLook: String { L10n.text("settings-page-look") }
        public static var pageLinks: String { L10n.text("settings-page-links") }
        public static var sectionTasks: String { L10n.text("settings-section-tasks") }
        public static var autoMoveDone: String { L10n.text("settings-auto-move-done") }
        public static var sectionSpaces: String { L10n.text("settings-section-spaces") }
        public static var swipeSpaces: String { L10n.text("settings-swipe-spaces") }
        public static var sectionFocus: String { L10n.text("settings-section-focus") }
        public static var focusWindow: String { L10n.text("settings-focus-window") }
        public static var focusOnPomodoro: String { L10n.text("settings-focus-on-pomodoro") }
        public static var sectionAgents: String { L10n.text("settings-section-agents") }
        public static var agentsAccess: String { L10n.text("settings-agents-access") }
        public static var serverAddress: String { L10n.text("settings-server-address") }
        public static var claudeCommand: String { L10n.text("settings-claude-command") }
        public static var sectionApp: String { L10n.text("settings-section-app") }
        public static var version: String { L10n.text("settings-version") }
        public static var language: String { L10n.text("settings-language") }
        public static var updates: String { L10n.text("settings-updates") }
        public static var check: String { L10n.text("settings-check") }
        public static var whatsNew: String { L10n.text("settings-whats-new") }
        public static var show: String { L10n.text("settings-show") }
        public static var sectionDurations: String { L10n.text("settings-section-durations") }
        public static var work: String { L10n.text("settings-work") }
        public static var shortBreak: String { L10n.text("settings-short-break") }
        public static var longBreak: String { L10n.text("settings-long-break") }
        public static var longBreakEvery: String { L10n.text("settings-long-break-every") }
        public static func everyValue(_ n: Int) -> String { L10n.text("settings-every-value", ["n": "\(n)"]) }
        public static func minutesValue(_ n: UInt32) -> String { L10n.text("settings-minutes-value", ["n": "\(n)"]) }
        public static var sectionPhases: String { L10n.text("settings-section-phases") }
        public static var autoBreak: String { L10n.text("settings-auto-break") }
        public static var autoWork: String { L10n.text("settings-auto-work") }
        public static var sectionSound: String { L10n.text("settings-section-sound") }
        public static var soundEnd: String { L10n.text("settings-sound-end") }
        public static var melody: String { L10n.text("settings-melody") }
        public static var sectionTracking: String { L10n.text("settings-section-tracking") }
        public static var workColumn: String { L10n.text("settings-work-column") }
        public static var pomodoroRunning: String { L10n.text("settings-pomodoro-running") }
        public static var sectionAppearance: String { L10n.text("settings-section-appearance") }
        public static var theme: String { L10n.text("settings-theme") }
        public static var accent: String { L10n.text("settings-accent") }
        public static var icon: String { L10n.text("settings-icon") }
        public static var iconYellow: String { L10n.text("settings-icon-yellow") }
        public static var iconClassic: String { L10n.text("settings-icon-classic") }
        public static var iconBasket: String { L10n.text("settings-icon-basket") }
        public static var spaceAccent: String { L10n.text("settings-space-accent") }
        public static var sectionNested: String { L10n.text("settings-section-nested") }
        public static var sectionProps: String { L10n.text("settings-section-props") }
        public static var sectionBlocker: String { L10n.text("settings-section-blocker") }
        public static var blockerBlock: String { L10n.text("settings-blocker-block") }
        public static var blockerAccess: String { L10n.text("settings-blocker-access") }
        public static var blockerOpenSettings: String { L10n.text("settings-blocker-open-settings") }
        public static var blockerSite: String { L10n.text("settings-blocker-site") }
        public static var blockerSitePlaceholder: String { L10n.text("settings-blocker-site-placeholder") }
        public static var blockerApp: String { L10n.text("settings-blocker-app") }
        public static var blockerAddApp: String { L10n.text("settings-blocker-add-app") }
        public static var blockerRunning: String { L10n.text("settings-blocker-running") }
    }

    /// The blocker's word over the screen.
    public enum Blocker {
        public static var message: String { L10n.text("blocker-message") }
    }

    /// The pomodoro drum and popover.
    public enum Pomodoro {
        public static var drumWork: String { L10n.text("drum-work") }
        public static var drumBreak: String { L10n.text("drum-break") }
        public static var settings: String { L10n.text("pomodoro-settings") }
    }

    /// The timer bar in the window.
    public enum TimerBar {
        public static var durations: String { L10n.text("timerbar-durations") }
        public static var skipBreak: String { L10n.text("timerbar-skip-break") }
        public static var stop: String { L10n.text("timerbar-stop") }
        public static func breakLabel(_ time: String) -> String {
            L10n.text("timerbar-break-label", ["time": time])
        }
        public static var stopwatch: String { L10n.text("timerbar-stopwatch") }
        public static var pomodoro: String { L10n.text("timerbar-pomodoro") }
    }

    /// Pomodoro notifications.
    public enum Notif {
        public static var startBreak: String { L10n.text("notif-start-break") }
        public static var startWork: String { L10n.text("notif-start-work") }
        public static var pomodoroDone: String { L10n.text("notif-pomodoro-done") }
        public static var longBreak: String { L10n.text("notif-long-break") }
        public static var breakTime: String { L10n.text("notif-break-time") }
        public static var breakOver: String { L10n.text("notif-break-over") }
        public static var workTime: String { L10n.text("notif-work-time") }
        public static var phaseOver: String { L10n.text("notif-phase-over") }
        public static var phaseNext: String { L10n.text("notif-phase-next") }
        public static var off: String { L10n.text("notif-off") }
        public static var offHint: String { L10n.text("notif-off-hint") }
        public static var turnOn: String { L10n.text("notif-turn-on") }
    }

    /// The status bar timer.
    public enum Status {
        public static var open: String { L10n.text("statusbar-open") }
        public static var settings: String { L10n.text("statusbar-settings") }
        public static var startPomodoro: String { L10n.text("statusbar-start-pomodoro") }
        public static var startTimer: String { L10n.text("statusbar-start-timer") }
        public static var quit: String { L10n.text("statusbar-quit") }
        public static var pomodoroTab: String { L10n.text("statusbar-pomodoro-tab") }
        public static var timerTab: String { L10n.text("statusbar-timer-tab") }
        public static var playPause: String { L10n.text("statusbar-play-pause") }
        public static var noTasks: String { L10n.text("statusbar-no-tasks") }
    }

    /// The time log window.
    public enum TimeLog {
        public static var title: String { L10n.text("timelog-title") }
        public static var round: String { L10n.text("timelog-round") }
        public static var roundOff: String { L10n.text("timelog-round-off") }
        public static var round5: String { L10n.text("timelog-round-5") }
        public static var round10: String { L10n.text("timelog-round-10") }
        public static var empty: String { L10n.text("timelog-empty") }
        public static var saveCSV: String { L10n.text("timelog-save-csv") }
        public static var others: String { L10n.text("timelog-others") }
        public static var csvHeader: String { L10n.text("timelog-csv-header") }
        public static func csvTotal(_ total: String) -> String {
            L10n.text("timelog-csv-total", ["total": total])
        }
        public static func reportTotal(_ total: String) -> String {
            L10n.text("timelog-report-total", ["total": total])
        }
    }

    /// Short durations; minutes as strings keep the two-digit formatting.
    public enum Duration {
        public static func minutesShort(_ n: Int) -> String { L10n.text("minutes-short", ["n": "\(n)"]) }
        public static func hoursMinutesShort(_ h: Int, _ m: String) -> String {
            L10n.text("hours-minutes-short", ["h": "\(h)", "m": m])
        }
        public static func minutesLong(_ n: Int) -> String { L10n.text("minutes-long", ["n": "\(n)"]) }
        public static func hoursMinutesLong(_ h: Int, _ m: String) -> String {
            L10n.text("hours-minutes-long", ["h": "\(h)", "m": m])
        }
        public static var underMinute: String { L10n.text("under-minute") }
    }

    /// The properties block of a task's page (owner 2026-12-19).
    public enum Props {
        public static var title: String { L10n.text("props-title") }
        public static var export: String { L10n.text("props-export") }
        public static var hide: String { L10n.text("props-hide") }
        public static var icon: String { L10n.text("props-icon") }
        public static var column: String { L10n.text("props-column") }
        public static var parent: String { L10n.text("props-parent") }
        public static var due: String { L10n.text("props-due") }
        public static var time: String { L10n.text("props-time") }
        public static var created: String { L10n.text("props-created") }
        public static var overdue: String { L10n.text("props-overdue") }
        public static var empty: String { L10n.text("props-empty") }
        public static var untitled: String { L10n.text("props-untitled") }
        public static var tomorrow: String { L10n.text("props-tomorrow") }
        public static var inWeek: String { L10n.text("props-in-week") }
        public static var pickDate: String { L10n.text("props-pick-date") }
        public static var noDue: String { L10n.text("props-no-due") }
        public static var underMinute: String { L10n.text("props-under-minute") }
        public static var counting: String { L10n.text("props-counting") }
        public static var notRunning: String { L10n.text("props-not-running") }
        public static var onBreak: String { L10n.text("props-on-break") }
        public static func timeToday(_ total: String, _ today: String) -> String {
            L10n.text("props-time-today", ["total": total, "today": today])
        }
        public static func countedOnParent(_ task: String) -> String {
            L10n.text("props-counted-on-parent", ["task": task])
        }
        public static func otherSpace(_ space: String) -> String {
            L10n.text("props-other-space", ["space": space])
        }
    }

    /// The detail pane (inspector).
    public enum Detail {
        public static var hintClick: String { L10n.text("detail-hint-click") }
        public static var hintOpen: String { L10n.text("detail-hint-open") }
        public static var slashHint: String { L10n.text("detail-slash-hint") }
        public static var descriptionPlaceholder: String { L10n.text("detail-description-placeholder") }
        public static func copy(_ today: String, _ total: String) -> String {
            L10n.text("detail-copy", ["today": today, "total": total])
        }
    }

    /// The keyboard help sheet.
    public enum HelpSheet {
        public static var title: String { L10n.text("help-sheet-title") }
        public static var sectionEditing: String { L10n.text("help-sheet-section-editing") }
        public static var sectionApp: String { L10n.text("help-sheet-section-app") }
        public static var newTask: String { L10n.text("help-sheet-new-task") }
        public static var deleteEmpty: String { L10n.text("help-sheet-delete-empty") }
        public static var indent: String { L10n.text("help-sheet-indent") }
        public static var moveVertical: String { L10n.text("help-sheet-move-vertical") }
        public static var moveAcross: String { L10n.text("help-sheet-move-across") }
        public static var openSpace: String { L10n.text("help-sheet-open-space") }
        public static var selectItem: String { L10n.text("help-sheet-select-item") }
        public static var duplicate: String { L10n.text("help-sheet-duplicate") }
        public static var dragCopy: String { L10n.text("help-sheet-drag-copy") }
        public static var addToSelection: String { L10n.text("help-sheet-add-to-selection") }
        public static var openInspector: String { L10n.text("help-sheet-open-inspector") }
        public static var timeLog: String { L10n.text("help-sheet-time-log") }
        public static var extendSelection: String { L10n.text("help-sheet-extend-selection") }
        public static var action: String { L10n.text("help-sheet-action") }
        public static var combo: String { L10n.text("help-sheet-combo") }
    }

    public enum Update {
        public static var important: String { L10n.text("update-important") }
        public static var requiredTitle: String { L10n.text("update-required-title") }
        public static var requiredDetail: String { L10n.text("update-required-detail") }
        public static var lookOnly: String { L10n.text("update-look-only") }
        public static var updateNow: String { L10n.text("update-now") }
        public static var checking: String { L10n.text("update-checking") }
        public static var found: String { L10n.text("update-found") }
        public static var downloading: String { L10n.text("update-downloading") }
        public static var extracting: String { L10n.text("update-extracting") }
        public static var ready: String { L10n.text("update-ready") }
        public static var installing: String { L10n.text("update-installing") }
        public static var upToDate: String { L10n.text("update-up-to-date") }
        public static var failed: String { L10n.text("update-failed") }
        public static func checkingDetail(_ version: String) -> String {
            L10n.text("update-checking-detail", ["version": version])
        }
        public static func foundDetail(_ new: String, _ current: String) -> String {
            L10n.text("update-found-detail", ["new": new, "current": current])
        }
        public static var downloadingDetail: String { L10n.text("update-downloading-detail") }
        public static var extractingDetail: String { L10n.text("update-extracting-detail") }
        public static func readyDetail(_ version: String) -> String {
            L10n.text("update-ready-detail", ["version": version])
        }
        public static var installingDetail: String { L10n.text("update-installing-detail") }
        public static func upToDateDetail(_ version: String) -> String {
            L10n.text("update-up-to-date-detail", ["version": version])
        }
        public static var install: String { L10n.text("update-install") }
        public static var later: String { L10n.text("update-later") }
        public static var failCheck: String { L10n.text("update-fail-check") }
        public static var failDownload: String { L10n.text("update-fail-download") }
        public static var failSignature: String { L10n.text("update-fail-signature") }
        public static var failInstall: String { L10n.text("update-fail-install") }
        public static var failInfo: String { L10n.text("update-fail-info") }
    }

    /// The release history sheet.
    public enum History {
        public static var loading: String { L10n.text("history-loading") }
        public static var failed: String { L10n.text("history-failed") }
    }

    /// The agent bridge (MCP).
    public enum Agent {
        public static var closed: String { L10n.text("agent-closed") }
        public static func failed(_ error: String) -> String {
            L10n.text("agent-failed", ["error": error])
        }
        public static func needArg(_ key: String) -> String {
            L10n.text("agent-need-arg", ["key": key])
        }
        public static var noTask: String { L10n.text("agent-no-task") }
        public static var noSpace: String { L10n.text("agent-no-space") }
        public static func noTool(_ name: String) -> String {
            L10n.text("agent-no-tool", ["name": name])
        }
        public static func noTaskId(_ id: String) -> String {
            L10n.text("agent-no-task-id", ["id": id])
        }
        public static func noColumnId(_ id: String) -> String {
            L10n.text("agent-no-column-id", ["id": id])
        }
        public static var presence: String { L10n.text("agent-presence") }
    }

    /// Words shared by several screens.
    public enum Common {
        public static var cancel: String { L10n.text("action-cancel") }
        public static var done: String { L10n.text("action-done") }
        public static var ok: String { L10n.text("action-ok") }
        public static var delete: String { L10n.text("action-delete") }
        public static var copy: String { L10n.text("action-copy") }
        public static var total: String { L10n.text("action-total") }
        public static var today: String { L10n.text("action-today") }
        public static var stop: String { L10n.text("action-stop") }
        public static var pause: String { L10n.text("action-pause") }
        public static var resume: String { L10n.text("action-resume") }
        public static var skip: String { L10n.text("action-skip") }
        public static var rename: String { L10n.text("action-rename") }
        public static var keySpace: String { L10n.text("key-space") }
    }
}
