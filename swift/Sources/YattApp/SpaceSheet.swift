import AppKit
import SwiftUI
import YattUI

/// A space's name and sign, asked for in one sheet laid out as the help
/// sheet is (owner 2026-12-13): the plate of the tab three times over, the
/// signs to pick from, the name, two capsules.
@MainActor
enum SpaceSheet {
    static func ask(
        _ title: String, name: String, icon: String, color: NSColor, in window: NSWindow,
        done: @escaping (_ name: String, _ icon: String) -> Void
    ) {
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        let view = SpaceForm(title: title, color: Color(nsColor: color), name: name, icon: icon) {
            [weak window, weak sheet] result in
            guard let window, let sheet else { return }
            window.endSheet(sheet)
            if let result { done(result.0, result.1) }
        }
        let host = NSHostingController(rootView: view)
        sheet.contentViewController = host
        sheet.setContentSize(host.view.fittingSize)
        window.beginSheet(sheet)
    }

    static func confirmDelete(
        _ name: String, icon: String, color: NSColor, in window: NSWindow, done: @escaping () -> Void
    ) {
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        let view = DeleteForm(name: name, icon: icon, color: Color(nsColor: color)) {
            [weak window, weak sheet] yes in
            guard let window, let sheet else { return }
            window.endSheet(sheet)
            if yes { done() }
        }
        let host = NSHostingController(rootView: view)
        sheet.contentViewController = host
        sheet.setContentSize(host.view.fittingSize)
        window.beginSheet(sheet)
    }
}

private struct DeleteForm: View {
    let name: String
    let icon: String
    let color: Color
    let finish: (Bool) -> Void

    var body: some View {
        VStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(color)
                .frame(width: 60, height: 60)
                .overlay(Image(systemName: icon).font(.system(size: 27)).foregroundStyle(.white))
            Text("Удалить спейс «\(name)»?")
                .font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center)
            Text("Задачи и файлы будут стёрты. 5 секунд это можно отменить кликом по вкладке.")
                .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                capsule("Отмена", .primary) { finish(false) }.keyboardShortcut(.cancelAction)
                capsule("Удалить", .red) { finish(true) }
            }
        }
        .padding(18)
        .frame(width: 280)
    }

    private func capsule(_ text: String, _ ink: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(ink)
                .frame(maxWidth: .infinity).frame(height: 32)
                .background(Capsule().fill(ink.opacity(0.1)))
                .overlay(Capsule().stroke(ink.opacity(0.12)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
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
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(color)
                .frame(width: 60, height: 60)
                .overlay(
                    SwapIcon(symbol: icon).font(.system(size: 27)).foregroundStyle(.white)
                )
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 4), count: 6), spacing: 4) {
                ForEach(SpaceIcons.all, id: \.self) { sign in
                    Button { icon = sign } label: {
                        Image(systemName: sign)
                            .font(.system(size: 15))
                            .frame(width: 36, height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(sign == icon ? 0.12 : 0))
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            TextField("Например, Работа", text: $name)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($typing)
                .onSubmit(accept)
            HStack(spacing: 8) {
                capsule("Отмена") { finish(nil) }.keyboardShortcut(.cancelAction)
                capsule("Готово", action: accept).keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 280)
        .onAppear { typing = true }
    }

    private func accept() {
        if !trimmed.isEmpty { finish((trimmed, icon)) }
    }

    /// The help sheet's «Понятно»: a light solid capsule with a hairline.
    private func capsule(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity).frame(height: 32)
                .background(Capsule().fill(Color.primary.opacity(0.1)))
                .overlay(Capsule().stroke(Color.primary.opacity(0.12)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
