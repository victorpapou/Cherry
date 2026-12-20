#if PATCHES_ENABLED
import XCTest

@testable import YattApp

/// Video links from Slavik become video blocks; other links stay links.
final class SlavikVideoTests: XCTestCase {
    func test_onlySlavikVideosAreTaken() {
        let base = "https://slavik.place-cv-ceo.workers.dev/f/ab/x"
        let details = "text\n\n[Видео](\(base)/video_1.mp4)\n\n[Файл](\(base)/2_a.pdf)\n\n[Кружок](\(base)/video_note_3.mp4)\n\n[v](https://example.com/a.mp4)"
        XCTAssertEqual(
            SlavikBridge.videoLinks(in: details).map(\.url.lastPathComponent),
            ["video_1.mp4", "video_note_3.mp4"]
        )
    }
}
#endif
