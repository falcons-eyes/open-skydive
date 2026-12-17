#if os(macOS)
import CoreGraphics
import XCTest
@testable import SkydiveMac

final class BarLayoutTests: XCTestCase {
    private let content = CGSize(width: 360, height: 56)

    func testBottomCentered() {
        let visible = CGRect(x: 0, y: 80, width: 1440, height: 820)
        let frame = BarLayout.frame(contentSize: content, visibleFrame: visible, placement: .bottom)
        XCTAssertEqual(frame.origin.x, 540)
        XCTAssertEqual(frame.origin.y, 96)
        XCTAssertEqual(frame.size, content)
    }

    func testTopCentered() {
        let visible = CGRect(x: 0, y: 80, width: 1440, height: 820)
        let frame = BarLayout.frame(contentSize: content, visibleFrame: visible, placement: .top)
        XCTAssertEqual(frame.origin.y, 80 + 820 - 16 - 56)
        XCTAssertEqual(frame.origin.x, 540)
        XCTAssertEqual(frame.size, content)
    }

    func testFrameUsesGivenScreen() {
        let visible = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let frame = BarLayout.frame(contentSize: content, visibleFrame: visible, placement: .bottom)
        XCTAssertEqual(frame.origin.x, 1440 + (1920 - 360) / 2)
        XCTAssertEqual(frame.origin.y, 16)
    }

    func testCoveredForcesTop() {
        XCTAssertEqual(BarLayout.placement(preferred: .bottom, coveredByBar: true), .top)
        XCTAssertEqual(BarLayout.placement(preferred: .bottom, coveredByBar: false), .bottom)
        XCTAssertEqual(BarLayout.placement(preferred: .top, coveredByBar: false), .top)
    }
}
#endif
