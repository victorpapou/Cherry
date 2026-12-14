import AppKit

/// Temporary (2026-12-14): records what moves the board sideways, to catch the
/// page travelling on its own after a swipe. No task text goes in. Remove once
/// the cause is found.
@MainActor
enum ScrollTrace {
    private static let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/Yatt-scroll.log")
    private static let start = Date()
    private static let handle: FileHandle? = {
        // Only the app writes it, not the tests.
        guard AppVersion.isBundled else { return nil }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try? FileHandle(forWritingTo: url)
    }()

    static func note(_ text: @autoclosure () -> String) {
        guard let handle else { return }
        let line = String(format: "%9.3f ", Date().timeIntervalSince(start)) + text() + "\n"
        try? handle.write(contentsOf: Data(line.utf8))
    }

    /// Where the board stands now: scroll, both shifts, what is animating.
    static func board(_ scroll: NSScrollView) -> String {
        let clip = scroll.contentView
        let doc = scroll.documentView
        func shift(_ view: NSView?) -> CGFloat {
            view?.layer?.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? 0
        }
        return "x=\(clip.bounds.minX) doc=\(doc?.frame.width ?? 0) clip=\(clip.bounds.width) "
            + "clipShift=\(shift(clip)) docShift=\(shift(doc)) "
            + "anim=\(clip.layer?.animationKeys() ?? [])/\(doc?.layer?.animationKeys() ?? [])"
    }
}
