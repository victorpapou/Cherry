import AppKit
import Quartz

/// Quick Look over a task's pictures (owner 2026-12-13: a click opens them).
/// The arrows walk the rest of them; Space and Esc close.
@MainActor
final class PicturePreview: NSObject, @preconcurrency QLPreviewPanelDataSource {
    static let shared = PicturePreview()
    private var urls: [URL] = []

    func show(paths: [String], at index: Int = 0) {
        urls = paths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.updateController()
            panel.makeKeyAndOrderFront(nil)
        }
        // The panel found no controller of its own in the chain: feed it.
        panel.dataSource = self
        panel.reloadData()
        panel.currentPreviewItemIndex = min(index, urls.count - 1)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        urls[index] as NSURL
    }
}
