import AppKit
import SwiftUI
import YattUI

/// The column's icon, drawn by SwiftUI so that a change of symbol is the
/// system's own «replace» (owner 2026-12-13).
@MainActor
final class HeaderIconModel: ObservableObject {
    @Published var symbol = ""
    @Published var lit = false

    func show(_ name: String) {
        guard name != symbol else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { symbol = name; return }
        withAnimation(.spring(duration: 0.12, bounce: 0.35)) { symbol = name }
    }
}

struct HeaderIcon: View {
    @ObservedObject var model: HeaderIconModel

    var body: some View {
        Image(systemName: model.symbol)
            .font(.system(size: Typography.columnIconSymbolSize))
            .foregroundStyle(Color(nsColor: model.lit ? .secondaryLabelColor : Palette.textSecondary))
            .contentTransition(.symbolEffect(.replace, options: .speed(2.5)))
            .animation(.spring(duration: 0.12, bounce: 0.35), value: model.symbol)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
