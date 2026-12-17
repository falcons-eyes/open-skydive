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
    // MARK: Panel frame (glass size + clear margin)

    private let visible = CGRect(x: 0, y: 80, width: 1440, height: 820)

    func testPanelFrameKeepsVisibleGlassSixteenPointsAboveDock() {
        // Fitting size includes a 14 pt clear margin on every side; the glass is 360 x 56.
        let panel = BarLayout.panelFrame(fittingSize: CGSize(width: 388, height: 84),
                                         visibleFrame: visible, placement: .bottom, margin: 14)
        XCTAssertEqual(panel, CGRect(x: 526, y: 82, width: 388, height: 84))
        XCTAssertEqual(panel.insetBy(dx: 14, dy: 14).minY, visible.minY + BarLayout.edgeInset)
    }

    func testPanelFrameKeepsVisibleGlassSixteenPointsBelowTop() {
        let panel = BarLayout.panelFrame(fittingSize: CGSize(width: 388, height: 84),
                                         visibleFrame: visible, placement: .top, margin: 14)
        XCTAssertEqual(panel, CGRect(x: 526, y: 814, width: 388, height: 84))
        XCTAssertEqual(panel.insetBy(dx: 14, dy: 14).maxY, visible.maxY - BarLayout.edgeInset)
    }

    func testPanelFrameGrowsUpwardAtBottom() {
        let small = BarLayout.panelFrame(fittingSize: CGSize(width: 388, height: 84),
                                         visibleFrame: visible, placement: .bottom, margin: 14)
        let tall = BarLayout.panelFrame(fittingSize: CGSize(width: 408, height: 400),
                                        visibleFrame: visible, placement: .bottom, margin: 14)
        XCTAssertEqual(tall.minY, small.minY)
        XCTAssertGreaterThan(tall.maxY, small.maxY)
        XCTAssertEqual(tall.midX, small.midX)
    }

    func testPanelFrameGrowsDownwardAtTop() {
        let small = BarLayout.panelFrame(fittingSize: CGSize(width: 388, height: 84),
                                         visibleFrame: visible, placement: .top, margin: 14)
        let tall = BarLayout.panelFrame(fittingSize: CGSize(width: 408, height: 400),
                                        visibleFrame: visible, placement: .top, margin: 14)
        XCTAssertEqual(tall.maxY, small.maxY)
        XCTAssertLessThan(tall.minY, small.minY)
    }

    func testPanelFrameWithZeroMarginMatchesFrame() {
        let size = CGSize(width: 360, height: 56)
        XCTAssertEqual(BarLayout.panelFrame(fittingSize: size, visibleFrame: visible, placement: .bottom, margin: 0),
                       BarLayout.frame(contentSize: size, visibleFrame: visible, placement: .bottom))
    }

    // MARK: Screen choice

    func testQuartzRectToAppKit() {
        // Primary screen 900 pt tall: a window 50 pt below the top edge, 100 tall, sits at y 750.
        let rect = BarLayout.appKitRect(fromQuartz: CGRect(x: 100, y: 50, width: 200, height: 100),
                                        primaryScreenHeight: 900)
        XCTAssertEqual(rect, CGRect(x: 100, y: 750, width: 200, height: 100))
    }

    func testScreenIndexPicksLargestIntersection() {
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900),
                       CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
        // Straddles both, mostly on the second.
        XCTAssertEqual(BarLayout.screenIndex(containing: CGRect(x: 1340, y: 100, width: 800, height: 600),
                                             screenFrames: screens), 1)
        // Mostly on the first.
        XCTAssertEqual(BarLayout.screenIndex(containing: CGRect(x: 1000, y: 100, width: 600, height: 600),
                                             screenFrames: screens), 0)
    }

    func testScreenIndexFallsBackToCenterThenNil() {
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900),
                       CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
        // A zero-size frame intersects nothing; its center is on the second screen.
        XCTAssertEqual(BarLayout.screenIndex(containing: CGRect(x: 2000, y: 500, width: 0, height: 0),
                                             screenFrames: screens), 1)
        // Off every screen.
        XCTAssertNil(BarLayout.screenIndex(containing: CGRect(x: -5000, y: -5000, width: 100, height: 100),
                                           screenFrames: screens))
    }
}
#endif
