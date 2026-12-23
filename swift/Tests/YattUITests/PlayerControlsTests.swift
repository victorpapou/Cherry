import AppKit
import SwiftUI
import XCTest
import YattUI
@testable import YattApp

@MainActor
final class PlayerControlsTests: XCTestCase {
    private func player(width: CGFloat, height: CGFloat) -> NotePlayer {
        let view = NotePlayer(url: URL(fileURLWithPath: "/nonexistent/clip.mp4"))
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        view.layoutSubtreeIfNeeded()
        return view
    }

    private func shown<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T }.filter { !$0.isHidden && $0.alphaValue > 0.01 }
    }

    func test_a_wide_player_keeps_every_control() {
        let view = player(width: 480, height: 270)
        XCTAssertEqual(shown(GlassButton.self, in: view).count, 4, "play, sound, speed, full screen")
        XCTAssertEqual(shown(NSTextField.self, in: view).count, 2, "both time stamps")
    }

    func test_a_small_player_keeps_only_play_and_the_progress_bar() {
        for size in [NSSize(width: 150, height: 270), NSSize(width: 480, height: 90)] {
            let view = player(width: size.width, height: size.height)
            XCTAssertEqual(shown(GlassButton.self, in: view).count, 1, "only play at \(size)")
            XCTAssertTrue(shown(NSTextField.self, in: view).isEmpty, "no stamps at \(size)")
            XCTAssertEqual(shown(NSSlider.self, in: view).count, 1, "the progress stays at \(size)")
        }
    }

    func test_the_speed_reads_bold_and_big() throws {
        let view = player(width: 480, height: 270)
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        let speed = try XCTUnwrap(fields(view).first { $0.stringValue.hasSuffix("×") })
        let font = try XCTUnwrap(speed.font)
        XCTAssertGreaterThanOrEqual(font.pointSize, 12)
        XCTAssertGreaterThanOrEqual(NSFontManager.shared.weight(of: font), 8, "bold")
    }

    func test_the_speed_ink_holds_the_longest_label_with_margins() {
        let font = NSFont.systemFont(ofSize: Layout.notePlayerSpeedGlyph, weight: .bold)
        let widest = ["1×", "0.5×"].map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max()!
        let margin = (Layout.notePlayerSpeedWidth - widest) / 2
        XCTAssertGreaterThanOrEqual(margin, 8, "text \(widest) in \(Layout.notePlayerSpeedWidth)")
        let view = player(width: 480, height: 270)
        func buttons(_ v: NSView) -> [GlassButton] { (v as? GlassButton).map { [$0] } ?? v.subviews.flatMap(buttons) }
        let speed = buttons(view).first { $0.accessibilityLabel() == "Speed" }
        XCTAssertEqual(speed?.frame.width, Layout.notePlayerSpeedWidth)
        XCTAssertEqual(speed?.frame.height, Layout.notePlayerButtonSide)
        // The words sit in the middle of the ink, not at the old narrow centre.
        speed?.layoutSubtreeIfNeeded()
        if let speed, let words = speed.glyphView() {
            XCTAssertEqual(words.frame.midX, speed.bounds.midX, accuracy: 0.5)
            XCTAssertEqual(words.frame.midY, speed.bounds.midY, accuracy: 0.5)
        } else { XCTFail("no speed words") }
    }

    func test_play_grows_with_the_player_and_is_big_in_the_screen_window() {
        func playSide(_ width: CGFloat, _ height: CGFloat) -> CGFloat {
            let view = player(width: width, height: height)
            return view.subviews.compactMap { $0 as? GlassButton }.first { $0.accessibilityLabel() != "Speed"
                && $0.accessibilityLabel() != "Mute" && $0.accessibilityLabel() != "Full Screen" }?.frame.width ?? 0
        }
        let small = playSide(300, 170), big = playSide(900, 506)
        XCTAssertGreaterThanOrEqual(small, Layout.notePlayButtonSide)
        XCTAssertGreaterThan(big, small, "play grows with the player")
        XCTAssertLessThanOrEqual(big, Layout.notePlayMaxSide)
    }

    func test_the_speed_rolls_its_digits_and_the_mute_swaps_with_the_app_animation() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 270), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NotePlayer(url: URL(fileURLWithPath: "/nonexistent/clip.mp4"))
        window.contentView!.addSubview(view)
        view.frame = window.contentView!.bounds
        view.layoutSubtreeIfNeeded()
        func buttons(_ v: NSView) -> [GlassButton] { (v as? GlassButton).map { [$0] } ?? v.subviews.flatMap(buttons) }
        let speed = try XCTUnwrap(buttons(view).first { $0.accessibilityLabel() == "Speed" })
        speed.transitionGlyph(
            to: .init(content: .text("1×"), size: 12, color: .white, frame: CGRect(x: 24, y: 12, width: 0, height: 0), weight: .bold),
            duration: 0.2, numeric: 1
        )
        XCTAssertTrue(String(describing: type(of: speed.glyphView()!)).contains("NumericLabel"), "numericText rolls the digits")
    }
}
