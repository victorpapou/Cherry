import AppKit

/// The one material of every button and island of buttons (owner 2026-12-23:
/// as the archive's filter button, everywhere).
@available(macOS 26.0, *)
public enum ButtonGlass {
    /// `interactive` is off only where the glass holds a field, not buttons.
    @MainActor
    public static func dress(_ glass: NSGlassEffectView, interactive: Bool = true) {
        glass.style = .regular
        if #available(macOS 27.0, *) { glass.effectIsInteractive = interactive }
        if glass.responds(to: NSSelectorFromString("setUseReducedShadowRadius:")) {
            glass.setValue(true, forKey: "useReducedShadowRadius")
        }
    }
}
