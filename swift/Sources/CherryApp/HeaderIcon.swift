import AppKit
import SwiftUI
import CherryUI

/// The column's icon, drawn by SwiftUI so that a change of symbol is the
/// system's own «replace» (owner 2026-12-13).
@MainActor
final class HeaderIconModel: ObservableObject {
    @Published var symbol = ""
    @Published var lit = false

    func show(_ name: String) {
        guard name != symbol else { return }
        symbol = name
    }
}

struct HeaderIcon: View {
    @ObservedObject var model: HeaderIconModel

    var body: some View {
        SwapIcon(symbol: model.symbol)
            .font(.system(size: Typography.columnIconSymbolSize))
            .foregroundStyle(Color(nsColor: model.lit ? .secondaryLabelColor : Palette.textSecondary))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
