import AppKit
import YattUI

/// The app's own icon (owner 2026-12-22): the light one ships as the
/// bundle's, the dark one sits beside it in `Assets.car`.
///
/// The running app wears the choice; the closed one, and what the system
/// draws itself (Finder, notifications), stay with the bundle's: a custom
/// icon written into the bundle would break its signature.
enum AppIcon: String, CaseIterable {
    case light, dark

    static let key = "cherry.appIcon"
    static var current: AppIcon {
        UserDefaults.standard.string(forKey: key).flatMap(AppIcon.init) ?? .light
    }

    var title: String {
        switch self {
        case .light: L10n.Theme.light
        case .dark: L10n.Theme.dark
        }
    }

    var asset: String {
        switch self {
        case .light: "Cherry"
        case .dark: "CherryDark"
        }
    }

    @MainActor var image: NSImage { NSImage(named: asset) ?? NSApp.applicationIconImage }

    /// `nil` gives the Dock back the bundle's own icon.
    @MainActor func apply() {
        NSApp.applicationIconImage = self == .light ? nil : NSImage(named: asset)
    }
}
