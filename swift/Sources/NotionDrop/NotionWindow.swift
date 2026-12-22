import AppKit
import ApplicationServices

/// What the screen says about a drop on Notion: the open page and the words
/// around the mouse. Notion itself takes only files from a drop and throws
/// text away, so the place is read through «Универсальный доступ» and the
/// task goes there by Notion's API (owner 2026-12-22).
public struct NotionSpot: Sendable, Equatable {
    /// The page's id; with a page open in a side peek, that one first.
    var pages: [String]
    /// The texts above the mouse, the nearest first, and those below it.
    var above: [String] = []
    var below: [String] = []
}

public enum NotionWindow {
    public static let bundle = "notion.id"

    public struct Found: Sendable, Equatable {
        public let pid: pid_t
        /// From the main screen's top left corner, as both the window list
        /// and accessibility count.
        public let frame: CGRect
    }

    /// From AppKit's screen point to the window list's.
    @MainActor public static func flipped(_ point: NSPoint) -> CGPoint {
        CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
    }

    /// Notion's window, if it is the one in front at the point.
    @MainActor public static func under(_ point: CGPoint) -> Found? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        for window in list {
            // The carried card and menus ride on levels of their own.
            guard window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point),
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t else { continue }
            let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            return owner == bundle ? Found(pid: pid, frame: frame) : nil
        }
        return nil
    }

    /// Chromium builds its tree only for those who say they read it, and not
    /// at once: asked for as the card leaves the window.
    @MainActor public static func wake() {
        guard AXIsProcessTrusted() else { return }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundle) {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.2)
            AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }

    /// The page in the window and the texts around the point; with no point,
    /// the page alone. Slow: not for the main thread.
    public nonisolated static func read(_ pid: pid_t, frame: CGRect?, at point: CGPoint?) -> NotionSpot? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let window = windows.first { frame != nil && self.frame($0).map { near($0, frame!) } == true }
            ?? value(app, kAXFocusedWindowAttribute).map { $0 as! AXUIElement } ?? windows.first
        guard let window else { return nil }
        var pages: [String] = [], words: [(text: String, frame: CGRect)] = []
        var stack = [window], seen = 0
        while let element = stack.popLast(), seen < 6000 {
            seen += 1
            let role = value(element, kAXRoleAttribute) as? String
            if role == "AXWebArea", let url = value(element, "AXURL") as? URL {
                for id in Self.pages(in: url) where !pages.contains(id) { pages.append(id) }
            }
            if role == "AXStaticText" {
                if point != nil, let text = value(element, kAXValueAttribute) as? String,
                   let frame = self.frame(element) { words.append((text, frame)) }
                continue
            }
            stack += (value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).reversed()
        }
        guard !pages.isEmpty else { return nil }
        guard let point else { return NotionSpot(pages: pages) }
        return NotionSpot(
            pages: pages,
            above: nearest(words.filter { $0.frame.midY <= point.y }, to: point),
            below: nearest(words.filter { $0.frame.midY > point.y }, to: point)
        )
    }

    /// The nearest first. Words are short and their block runs on to the
    /// right, so being right of them costs less than being left of them:
    /// that tells columns and the side peek apart.
    nonisolated static func nearest(_ words: [(text: String, frame: CGRect)], to point: CGPoint) -> [String] {
        func far(_ frame: CGRect) -> CGFloat {
            abs(frame.midY - point.y) + max(frame.minX - point.x, 0) + max(point.x - frame.maxX, 0) * 0.3
        }
        return words.sorted { far($0.frame) < far($1.frame) }.map(\.text)
    }

    /// The ids in a Notion address: `p=` is the page in the side peek, the
    /// path ends with the page under it.
    nonisolated static func pages(in url: URL) -> [String] {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let peek = parts?.queryItems?.first { $0.name == "p" }?.value
        let path = parts?.path.split(separator: "/").last.map(String.init)
        return [peek, path].compactMap { word in
            guard let id = word?.replacingOccurrences(of: "-", with: "").suffix(32), id.count == 32,
                  id.allSatisfy(\.isHexDigit) else { return nil }
            return String(id).lowercased()
        }
    }

    nonisolated private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2
    }

    nonisolated private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var found: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
    }

    nonisolated private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let found = value(element, "AXFrame"), CFGetTypeID(found) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        return AXValueGetValue(found as! AXValue, .cgRect, &frame) ? frame : nil
    }
}
