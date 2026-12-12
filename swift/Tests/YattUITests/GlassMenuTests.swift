import AppKit
import XCTest

@testable import YattApp

@MainActor
final class GlassMenuTests: XCTestCase {
    /// The owner of a shutting menu may drop it (another one opens): its panel
    /// must still leave the screen.
    func test_menuDroppedMidShut_stillLeaves() {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 100, y: 200, width: 40, height: 20))
        window.contentView!.addSubview(anchor)
        window.orderFront(nil)
        var menu: GlassMenu? = GlassMenu(content: NSView(), width: 100, height: 60)
        menu!.toggle(anchor: anchor)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(window.childWindows?.count ?? 0, 1)
        menu!.close()
        menu = nil
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(window.childWindows?.count ?? 0, 0)
        window.close()
    }
}

@MainActor
final class SpacePaletteTests: XCTestCase {
    func test_greyByDefaultAndFiveColors() {
        XCTAssertNil(SpacePalette.color(0))
        XCTAssertEqual(SpacePalette.count, 6)
        XCTAssertNotNil(SpacePalette.color(5))
        XCTAssertNil(SpacePalette.color(6))
    }
}
