import AppKit
import XCTest

@testable import YattApp

@MainActor
final class PlatePopTests: XCTestCase {
    /// The toss swells the plate about its centre through the layer's
    /// transform and settles back to 1.
    func test_toss_scalesThePlateAndSettles() {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 300, height: 60),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let face = TabFace()
        window.contentView!.addSubview(face)
        window.orderFront(nil)
        face.layoutSubtreeIfNeeded()
        // The badge is the face's first subview; the pop makes it layer-backed.
        guard let badge = face.subviews.first else { return XCTFail("no badge") }
        face.toss()
        guard let layer = badge.layer else { return XCTFail("no layer") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        let mid = layer.transform.m11
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let end = layer.transform.m11
        print("PLATE mid=\(mid) end=\(end)")
        XCTAssertGreaterThan(mid, 1.05, "the plate must be swollen mid-pop")
        XCTAssertEqual(end, 1.0, accuracy: 0.01, "the plate must settle back to 1")
        window.close()
    }
}
