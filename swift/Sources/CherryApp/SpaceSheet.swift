import AppKit
import SwiftUI
import CherryUI

/// A space's name and sign, asked for in one sheet laid out as the help
/// sheet is (owner 2026-12-13): the plate of the tab three times over, the
/// signs to pick from, the name, two capsules.
@MainActor
enum SpaceSheet {
    static func ask(
        _ title: String, name: String, icon: String, color: NSColor, in window: NSWindow,
        done: @escaping (_ name: String, _ icon: String) -> Void
    ) {
        let view = SpaceForm(title: title, color: Color(nsColor: color), name: name, icon: icon) { result in
            PanelSheet.close()
            if let result { done(result.0, result.1) }
        }
        // A click outside is the same as «Cancel» (owner 2026-12-22).
        PanelSheet.present(NSHostingView(rootView: view), over: window) { PanelSheet.close() }
    }

    static func confirmDelete(
        _ name: String, icon: String, color: NSColor, in window: NSWindow, done: @escaping () -> Void
    ) {
        let view = DeleteForm(name: name, icon: icon, color: Color(nsColor: color)) { yes in
            PanelSheet.close()
            if yes { done() }
        }
        PanelSheet.present(NSHostingView(rootView: view), over: window)
    }
}

/// A sheet's sign on liquid glass of the space's colour; it answers a press.
private struct SignPlate: View {
    let color: Color
    let icon: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        let box = SpaceIcons.box(of: icon, size: 27)
        let sign = SwapIcon(symbol: icon).font(.system(size: 27)).foregroundStyle(.white)
            .frame(width: box.width, height: box.height)
            .offset(SpaceIcons.opticalOffset(icon, size: 27))
            .frame(width: 60, height: 60) // square, centred
        if #available(macOS 26.0, *) {
            sign.glassEffect(.regular.tint(color).interactive(), in: shape)
        } else {
            sign.background(color, in: shape)
        }
    }
}

private struct DeleteForm: View {
    let name: String
    let icon: String
    let color: Color
    let finish: (Bool) -> Void

    var body: some View {
        VStack(spacing: 14) {
            SignPlate(color: color, icon: icon)
            Text(L10n.Space.removeQuestion(name))
                .font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center)
            Text(L10n.Space.removeWarning)
                .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                capsule(L10n.Common.cancel, .primary) { finish(false) }.keyboardShortcut(.cancelAction)
                capsule(L10n.Common.delete, .red) { finish(true) }
            }
        }
        .padding(18)
        .frame(width: 280)
    }

    private func capsule(_ text: String, _ ink: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(text) }.buttonStyle(SheetCapsule(ink: ink))
    }
}

private struct SpaceForm: View {
    let title: String
    let color: Color
    @State var name: String
    @State var icon: String
    let finish: ((String, String)?) -> Void
    @FocusState private var typing: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(spacing: 14) {
            Text(title).font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity)
            SignPlate(color: color, icon: icon)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 4), count: 6), spacing: 4) {
                ForEach(SpaceIcons.all, id: \.self) { sign in
                    Button { icon = sign } label: {
                        let box = SpaceIcons.box(of: sign, size: 15)
                        Image(systemName: sign)
                            .font(.system(size: 15))
                            .frame(width: box.width, height: box.height)
                            .offset(SpaceIcons.opticalOffset(sign, size: 15))
                            .frame(width: 36, height: 36) // square, centred
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(sign == icon ? 0.12 : 0))
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            TextField(L10n.Space.placeholder, text: $name)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($typing)
                .onSubmit(accept)
            HStack(spacing: 8) {
                capsule(L10n.Common.cancel) { finish(nil) }.keyboardShortcut(.cancelAction)
                capsule(L10n.Common.done, action: accept).keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 280)
        .onAppear { typing = true }
    }

    private func accept() {
        // Имя не обязательно: спейс может остаться безымянным, вкладка
        // покажет один значок (владелец 2026-12-18).
        finish((trimmed, icon))
    }

    private func capsule(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(text) }.buttonStyle(SheetCapsule(ink: .primary))
    }
}

/// The capsule across a sheet's foot: a wash of its ink, stronger under the
/// pointer and pressed.
struct SheetCapsule: ButtonStyle {
    let ink: Color

    func makeBody(configuration: Configuration) -> some View {
        Plate(label: configuration.label, ink: ink, pressed: configuration.isPressed)
    }

    private struct Plate<Label: View>: View {
        let label: Label
        let ink: Color
        let pressed: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ink)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(Capsule().fill(ink.opacity(!enabled ? 0.1 : pressed ? 0.2 : hovered ? 0.15 : 0.1)))
                .overlay(Capsule().stroke(ink.opacity(0.12)))
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Capsule())
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: Motion.Time.fast), value: hovered)
        }
    }
}
