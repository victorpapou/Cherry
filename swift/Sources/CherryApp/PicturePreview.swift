import AVKit
import AppKit
import Quartz

/// A view that shows pictures Quick Look can open. Rects are in its own
/// coordinates.
@MainActor
protocol PictureHost: NSView {
    /// The picture at `point` and the set the arrows walk.
    func pictureSet(at point: NSPoint) -> (paths: [String], index: Int)?
    /// The picture selected as text (the note only).
    var selectedPictures: (paths: [String], index: Int)? { get }
    /// Where `path` is drawn now.
    func pictureRect(for path: String) -> NSRect?
}

/// Quick Look over a task's pictures, as in Finder (owner 2026-12-13): a double
/// click (owner 2026-12-19) or Space over a picture opens it, the panel zooms out of the picture and
/// back into it, the arrows walk the rest, Space and Esc close.
@MainActor
final class PicturePreview: NSObject, @preconcurrency QLPreviewPanelDataSource,
    @preconcurrency QLPreviewPanelDelegate
{
    static let shared = PicturePreview()
    private var urls: [URL] = []
    private weak var host: (any PictureHost)?
    /// The pointer counts for Space only if it moved or clicked since the last
    /// typing, so a mouse resting on a picture does not swallow spaces.
    private var pointerArmed = false
    private var monitor: Any?
    /// The frame the panel stays at while open. Quick Look would otherwise
    /// resize it to every picture (owner 2026-12-13).
    private var locked: NSRect?
    private var observers: [any NSObjectProtocol] = []

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .mouseMoved, .leftMouseDown, .scrollWheel]
        ) { [weak self] event in
            let taken = MainActor.assumeIsolated { self?.takes(event) ?? false }
            return taken ? nil : event
        }
    }

    /// Whether the event opened a preview and goes no further.
    private func takes(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else {
            pointerArmed = true
            return false
        }
        let plainSpace = event.keyCode == 49
            && event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
        guard plainSpace else {
            pointerArmed = false
            return false
        }
        guard let window = event.window, window.attachedSheet == nil, !(window is QLPreviewPanel),
              (window.firstResponder as? NSTextView)?.hasMarkedText() != true
        else { return false }
        if let host = window.firstResponder as? any PictureHost, let hit = host.selectedPictures {
            if !event.isARepeat { show(paths: hit.paths, at: hit.index, from: host) }
            return true
        }
        guard pointerArmed, let content = window.contentView, let frame = content.superview else { return false }
        let pointer = window.mouseLocationOutsideOfEventStream
        var view = content.hitTest(frame.convert(pointer, from: nil))
        while let current = view {
            // A playing video keeps Space for itself.
            if current is AVPlayerView { return false }
            if let host = current as? any PictureHost {
                let point = host.convert(pointer, from: nil)
                guard ((host as? ColumnTextView)?.openRect ?? host.visibleRect).contains(point), let hit = host.pictureSet(at: point) else { return false }
                window.makeFirstResponder(host)
                if !event.isARepeat { show(paths: hit.paths, at: hit.index, from: host) }
                return true
            }
            view = current.superview
        }
        return false
    }

    func show(paths: [String], at index: Int = 0, from host: any PictureHost) {
        let current = paths.indices.contains(index) ? paths[index] : nil
        let present = paths.filter { FileManager.default.fileExists(atPath: $0) }
        guard !present.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.host = host
        urls = present.map { URL(fileURLWithPath: $0) }
        let start = current.flatMap { present.firstIndex(of: $0) } ?? 0
        if panel.isVisible {
            panel.reloadData()
            panel.currentPreviewItemIndex = start
        } else {
            panel.updateController()
            attach(panel)
            panel.reloadData()
            panel.currentPreviewItemIndex = start
            lock(panel, over: host.window)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// A modest panel over the middle of the app window. The user's own
    /// resizing and moving replace it.
    private func lock(_ panel: QLPreviewPanel, over window: NSWindow?) {
        guard let area = (window?.screen ?? NSScreen.main)?.visibleFrame else { return }
        let size = NSSize(width: min(920, area.width * 0.7), height: min(650, area.height * 0.75))
        let middle = window.map { NSPoint(x: $0.frame.midX, y: $0.frame.midY) }
            ?? NSPoint(x: area.midX, y: area.midY)
        let frame = NSRect(
            x: min(max(middle.x - size.width / 2, area.minX), area.maxX - size.width).rounded(),
            y: min(max(middle.y - size.height / 2, area.minY), area.maxY - size.height).rounded(),
            width: size.width, height: size.height
        )
        locked = frame
        watch(panel)
        panel.setFrame(frame, display: false)
    }

    private func watch(_ panel: QLPreviewPanel) {
        guard observers.isEmpty else { return }
        let on = { [weak self] (name: Notification.Name, act: @escaping @MainActor (PicturePreview, NSWindow) -> Void) in
            NotificationCenter.default.addObserver(forName: name, object: panel, queue: nil) { _ in
                MainActor.assumeIsolated {
                    guard let self, let window = QLPreviewPanel.shared() else { return }
                    act(self, window)
                }
            }
        }
        observers = [
            on(NSWindow.didResizeNotification) { preview, window in
                guard let frame = preview.locked, window.frame != frame, !window.inLiveResize,
                      !window.styleMask.contains(.fullScreen)
                else { return }
                window.setFrame(frame, display: true)
            },
            on(NSWindow.didEndLiveResizeNotification) { preview, window in preview.locked = window.frame },
            on(NSWindow.didMoveNotification) { preview, window in
                if window.frame.size == preview.locked?.size { preview.locked = window.frame }
            },
            on(NSWindow.willEnterFullScreenNotification) { preview, _ in preview.locked = nil },
        ]
    }

    func attach(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
    }

    func detach(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        urls[index] as NSURL
    }

    /// The picture on screen, for the zoom; empty (a plain fade) when it has
    /// scrolled away or is gone.
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        guard let path = item?.previewItemURL?.path, let host, let window = host.window,
              let rect = host.pictureRect(for: path), host.visibleRect.intersects(rect)
        else { return .zero }
        return window.convertToScreen(host.convert(rect, to: nil))
    }

    func previewPanel(
        _ panel: QLPreviewPanel!, transitionImageFor item: (any QLPreviewItem)!,
        contentRect: UnsafeMutablePointer<NSRect>!
    ) -> Any! {
        guard let path = item?.previewItemURL?.path else { return nil }
        return TaskImages.thumbnail(path)
    }
}
