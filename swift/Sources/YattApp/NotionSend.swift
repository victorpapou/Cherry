import AppKit
import NotionDrop
import YattFFIBindings
import YattUI

/// Tasks on their way to Notion; they stay on the board too.
@MainActor
enum NotionSend {
    /// Where the outcome is told.
    static weak var toasts: ToastCenter?

    /// The tasks with everything under them, as they stand in the columns.
    static func tasks(_ ids: [String], in editors: [ColumnTextView]) -> [NotionTask] {
        ids.flatMap { id -> [NotionTask] in
            guard let editor = editors.first(where: { $0.rows.contains { $0.id == id } }),
                  let at = editor.rows.firstIndex(where: { $0.id == id }) else { return [] }
            let rows = editor.rows[at..<editor.subtreeEnd(at)].map { (title: $0.title, done: $0.done, depth: Int($0.depth)) }
            return NotionTask.tree(rows[...])
        }
    }

    /// Dropped on Notion's window: it throws dropped text away, so the
    /// module writes the tasks into the page itself.
    static let target = DropTarget(wake: NotionWindow.wake) { ids, editors, screen in
        let point = NotionWindow.flipped(screen)
        guard let window = NotionWindow.under(point) else { return false }
        go(tasks(ids, in: editors)) { NotionWindow.read(window.pid, frame: window.frame, at: point) }
        return true
    }

    /// From the menu: the end of the page open in Notion.
    static func append(_ tasks: [NotionTask]) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: NotionWindow.bundle).first else {
            return tell(L10n.Notion.noPage, failed: true)
        }
        let pid = app.processIdentifier
        go(tasks) { NotionWindow.read(pid, frame: nil, at: nil) }
    }

    private static func go(_ tasks: [NotionTask], _ read: @escaping @Sendable () -> NotionSpot?) {
        guard !tasks.isEmpty else { return }
        guard AccessibilityEnforcer.trusted else {
            AccessibilityEnforcer.ask()
            return tell(L10n.Notion.noAccess, failed: true)
        }
        guard let token = NotionToken.read() else {
            tell(L10n.Notion.noToken, failed: true)
            NSApp.sendAction(#selector(AppDelegate.showSettingsAction(_:)), to: NSApp.delegate, from: nil)
            return
        }
        Task {
            let spot = await Task.detached { () -> NotionSpot? in
                // Notion's tree may still be growing.
                for _ in 0..<5 {
                    if let spot = read() { return spot }
                    try? await Task.sleep(for: .milliseconds(400))
                }
                return nil
            }.value
            guard let spot else { return tell(L10n.Notion.noPage, failed: true) }
            do {
                try await NotionAPI(token: token).send(tasks, to: spot)
                tell(L10n.Notion.sent, failed: false)
            } catch NotionAPI.Failure.token {
                tell(L10n.Notion.badToken, failed: true)
            } catch NotionAPI.Failure.page {
                tell(L10n.Notion.closedPage, failed: true)
            } catch {
                tell(L10n.Notion.failed, failed: true)
            }
        }
    }

    private static func tell(_ words: String, failed: Bool) {
        if failed { NSSound.beep() }
        toasts?.add(Toast(id: "notion." + words, title: words, duration: failed ? 8 : 3))
    }
}
