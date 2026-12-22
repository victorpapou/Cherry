import AppKit
import XCTest

@testable import YattApp

@MainActor
final class PanelSheetTests: XCTestCase {
    /// The focus ring stood still while the «New space» window grew: AppKit
    /// places it by the views' geometry, which a layer transform never changed
    /// (owner 2026-12-22).
    func test_the_scale_of_a_sheet_is_in_the_geometry_the_focus_ring_reads() throws {
        let parent = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 800, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        parent.isReleasedWhenClosed = false
        parent.orderFrontRegardless()
        defer { parent.orderOut(nil) }
        let field = NSTextField(frame: NSRect(x: 20, y: 20, width: 200, height: 24))
        let content = NSView()
        content.addSubview(field)
        content.widthAnchor.constraint(equalToConstant: 240).isActive = true
        content.heightAnchor.constraint(equalToConstant: 100).isActive = true
        PanelSheet.present(content, over: parent)
        defer { PanelSheet.close() }
        XCTAssertEqual(field.convert(field.bounds, to: nil).width, 180, accuracy: 0.5, "not scaled at the start")
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(field.convert(field.bounds, to: nil).width, 200, accuracy: 0.5)
        XCTAssertEqual(field.convert(field.bounds, to: nil).minX, 68, accuracy: 0.5, "not back in its place")
    }
}
