import AppKit
import YattUI

/// The app's own icon (owner 2026-12-22): the light one ships as the
/// bundle's. The app's own pictures of them are the system's renders saved
/// as they are: taken from `Assets.car`, an icon comes out in macOS 26's
/// look on macOS 27 too, with lights on two opposite corners.
///
/// The running app wears the choice; the closed one, and what the system
/// draws itself (Finder, notifications), stay with the bundle's: a custom
/// icon written into the bundle would break its signature.
enum AppIcon: String, CaseIterable {
    case light, dark, yellow, basket, basketDark

    static let key = "cherry.appIcon"
    static var current: AppIcon {
        UserDefaults.standard.string(forKey: key).flatMap(AppIcon.init) ?? .light
    }

    var title: String {
        switch self {
        case .light: L10n.Theme.light
        case .dark: L10n.Theme.dark
        case .yellow: L10n.Settings.iconYellow
        case .basket: L10n.Settings.iconBasket
        case .basketDark: L10n.Settings.iconBasketDark
        }
    }

    var asset: String {
        switch self {
        case .light: "AppIconLight"
        case .dark: "AppIconDark"
        case .yellow: "AppIconYellow"
        case .basket: "AppIconBasket"
        case .basketDark: "AppIconBasketDark"
        }
    }

    private static let images: [AppIcon: NSImage] = Dictionary(uniqueKeysWithValues: allCases.compactMap { icon in
        Bundle.main.url(forResource: icon.asset, withExtension: "png")
            .flatMap(NSImage.init(contentsOf:)).map { (icon, $0) }
    })

    @MainActor var image: NSImage { Self.images[self] ?? NSApp.applicationIconImage }

    /// `nil` gives the Dock back the bundle's own icon.
    @MainActor func apply() {
        NSApp.applicationIconImage = self == .light ? nil : Self.images[self]
    }
}
