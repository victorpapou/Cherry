import AppKit
import LinkPresentation
import UniformTypeIdentifiers

/// The name and icon of a linked page, fetched once and kept in Caches
/// (owner 2026-12-19: the one thing the app goes to the network for, besides
/// updates).
@MainActor
enum LinkMeta {
    static let arrived = Notification.Name("cherry.linkMetaArrived")

    final class Page {
        let title: String
        let icon: NSImage?
        init(title: String, icon: NSImage?) {
            self.title = title
            self.icon = icon
        }
    }

    private static var pages: [URL: Page] = [:]
    private static var icons: [String: NSImage] = [:]
    /// Asked in this run: a page that did not answer is not asked again.
    private static var asked: Set<URL> = []
    /// Tests stay off the network.
    static var fetches = NSClassFromString("XCTestCase") == nil

    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.viktor.cherry/links", isDirectory: true)

    private static func file(_ url: URL, _ kind: String) -> URL {
        // FNV-1a: stable between runs, unlike `hashValue`.
        let hash = url.absoluteString.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) {
            ($0 ^ UInt64($1)) &* 0x100_0000_01b3
        }
        return folder.appendingPathComponent("\(String(hash, radix: 16)).\(kind)")
    }

    static func page(_ url: URL) -> Page? {
        if let page = pages[url] { return page }
        guard url.scheme?.lowercased().hasPrefix("http") == true else { return nil }
        if let title = try? String(contentsOf: file(url, "title"), encoding: .utf8) {
            let page = Page(title: title, icon: NSImage(contentsOf: file(url, "icon")))
            pages[url] = page
            return page
        }
        if fetches, asked.insert(url).inserted { fetch(url) }
        return nil
    }

    /// The site's icon, from any of its pages seen before: a new link there
    /// stands with its logo at once, before its own name arrives.
    static func siteIcon(_ url: URL) -> NSImage? {
        guard let site = site(url) else { return nil }
        if let icon = icons[site.absoluteString] { return icon }
        let icon = NSImage(contentsOf: file(site, "icon"))
        icons[site.absoluteString] = icon
        return icon
    }

    private static func site(_ url: URL) -> URL? {
        url.host.flatMap { URL(string: "site://" + $0.lowercased()) }
    }

    static func keep(_ url: URL, title: String, icon: Data?) {
        pages[url] = Page(title: title, icon: icon.flatMap(NSImage.init(data:)))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? title.write(to: file(url, "title"), atomically: true, encoding: .utf8)
        try? icon?.write(to: file(url, "icon"), options: .atomic)
        if let icon, let site = site(url), let image = NSImage(data: icon) {
            icons[site.absoluteString] = image
            try? icon.write(to: file(site, "icon"), options: .atomic)
        }
        NotificationCenter.default.post(name: arrived, object: nil)
    }

    private static func fetch(_ url: URL) {
        // The provider must live until it answers.
        let provider = LPMetadataProvider()
        provider.startFetchingMetadata(for: url) { @Sendable metadata, _ in
            _ = provider
            guard let title = metadata?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty
            else { return }
            let done: @Sendable (Data?) -> Void = { icon in
                DispatchQueue.main.async { keep(url, title: title, icon: icon) }
            }
            guard let icon = metadata?.iconProvider else { return done(nil) }
            _ = icon.loadDataRepresentation(for: UTType.image) { data, _ in done(data) }
        }
    }
}
