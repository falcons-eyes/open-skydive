import CoreGraphics
import Foundation
import XCTest
@testable import SkydiveKit
@testable import SkydiveMac

final class WindowViewTests: XCTestCase {
    func testPointMapsZeroToThousandOntoTheFrame() {
        // A window on a second monitor to the left: negative x, below the menu bar.
        let frame = CGRect(x: -2000, y: 100, width: 1600, height: 900)
        XCTAssertEqual(WindowView.point(x: 0, y: 0, in: frame), CGPoint(x: -2000, y: 100))
        XCTAssertEqual(WindowView.point(x: 500, y: 500, in: frame), CGPoint(x: -1200, y: 550))
        // The far edges stay one point inside the window.
        XCTAssertEqual(WindowView.point(x: 1000, y: 1000, in: frame), CGPoint(x: -401, y: 999))
        XCTAssertNil(WindowView.point(x: -1, y: 10, in: frame))
        XCTAssertNil(WindowView.point(x: 10, y: 1000.5, in: frame))
        XCTAssertNil(WindowView.point(x: 10, y: 10, in: .zero))
    }

    func testImageSizeKeepsAspectAndCapsTheLongestSide() {
        let retina = WindowView.imageSize(for: CGRect(x: 0, y: 0, width: 1800, height: 1100), pixelsPerPoint: 2)
        XCTAssertEqual(retina.width, 1920)
        XCTAssertEqual(retina.height, 1173)
        let wide = WindowView.imageSize(for: CGRect(x: 0, y: 0, width: 3000, height: 1500), pixelsPerPoint: 2)
        XCTAssertEqual(wide.width, 1920)
        XCTAssertEqual(wide.height, 960)
        let small = WindowView.imageSize(for: CGRect(x: 0, y: 0, width: 400, height: 300), pixelsPerPoint: 1)
        XCTAssertEqual(small.width, 400)
        XCTAssertEqual(small.height, 300)
        let tall = WindowView.imageSize(for: CGRect(x: 0, y: 0, width: 500, height: 2400), pixelsPerPoint: 1)
        XCTAssertEqual(tall.height, 1920)
        XCTAssertEqual(tall.width, 400)
    }

    func testImageOnlyForSparseTrees() {
        // Blender: the window and its title, nothing to click.
        XCTAssertTrue(WindowView.wantsImage(roles: ["window", "statictext", "button", "button", "button"]))
        XCTAssertTrue(WindowView.wantsImage(roles: Array(repeating: "row", count: 40)), "rows and cells are containers")
        XCTAssertFalse(WindowView.wantsImage(roles: Array(repeating: "button", count: 6)))
        XCTAssertFalse(WindowView.wantsImage(roles: ["link", "link", "textfield", "button", "tab", "menuitem", "window"]))
    }

    func testDragPathEndsAtTheTargetInSmallSteps() {
        let a = CGPoint(x: 0, y: 0), b = CGPoint(x: 300, y: 0)
        let path = VirtualMouse.dragPath(from: a, to: b)
        XCTAssertEqual(path.count, 15)
        XCTAssertEqual(path.last, b)
        XCTAssertEqual(VirtualMouse.dragPath(from: a, to: CGPoint(x: 1, y: 1)).count, 4, "at least 4 steps")
        XCTAssertEqual(VirtualMouse.dragPath(from: a, to: CGPoint(x: 5000, y: 0)).count, 30, "at most 30 steps")
    }

    func testPointerActionsRoundTrip() throws {
        let cases: [(String, Action.Kind)] = [
            (#"{"action":"click_at","x":512,"y":300.5}"#, .clickAt(x: 512, y: 300.5, button: nil, count: nil)),
            (#"{"action":"click_at","x":1,"y":2,"button":"right","count":2}"#, .clickAt(x: 1, y: 2, button: "right", count: 2)),
            (#"{"action":"move_to","x":10,"y":20}"#, .moveTo(x: 10, y: 20)),
            (#"{"action":"drag","x":1,"y":2,"x2":3,"y2":4}"#, .drag(x: 1, y: 2, x2: 3, y2: 4)),
        ]
        for (json, kind) in cases {
            let a = try JSONDecoder().decode(Action.self, from: Data(json.utf8))
            XCTAssertEqual(a.kind, kind, json)
            let back = try JSONDecoder().decode(Action.self, from: try JSONEncoder().encode(a))
            XCTAssertEqual(back, a, json)
        }
        XCTAssertEqual(AgentActivity.title(for: Action(.clickAt(x: 1, y: 2, button: "right", count: nil)), label: { _ in nil }),
                       "화면 지점 오른쪽 클릭")
        XCTAssertEqual(AgentActivity.title(for: Action(.moveTo(x: 1, y: 2)), label: { _ in nil }), "포인터 이동")
    }

    func testObservationCarriesTheWindowImage() throws {
        let obs = Observation(seq: 4, app: "Blender", ui: [],
                              window: Crop(rect: [0, 25, 1800, 1100], jpegB64: "w"))
        let data = try JSONEncoder().encode(HostMessage.observation(obs))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let window = try XCTUnwrap(json["window"] as? [String: Any])
        XCTAssertEqual(window["jpeg_b64"] as? String, "w")
        XCTAssertEqual(try JSONDecoder().decode(HostMessage.self, from: data), .observation(obs))
    }
}

final class TargetWindowTests: XCTestCase {
    func testSmallFloatingWindowsNeverBecomeTheTarget() {
        func b(_ w: CGFloat, _ h: CGFloat) -> NSDictionary { CGRect(x: 0, y: 0, width: w, height: h).dictionaryRepresentation }
        XCTAssertFalse(AXDesktop.isDocumentSized(b(42, 42)), "Claude's launcher button")
        XCTAssertFalse(AXDesktop.isDocumentSized(nil))
        XCTAssertTrue(AXDesktop.isDocumentSized(b(1800, 1130)))
        XCTAssertTrue(AXDesktop.isDocumentSized(b(300, 232)))
    }
}

final class KeystrokeTypingTests: XCTestCase {
    func testUSKeysForDigitsPunctuationAndShiftedCharacters() {
        XCTAssertEqual(AXDesktop.keystroke(for: "-")?.code, 27)
        XCTAssertEqual(AXDesktop.keystroke(for: "2")?.code, 19)
        XCTAssertEqual(AXDesktop.keystroke(for: "2")?.shift, false)
        XCTAssertEqual(AXDesktop.keystroke(for: ".")?.code, 47)
        XCTAssertEqual(AXDesktop.keystroke(for: " ")?.code, 49)
        let capitalA = AXDesktop.keystroke(for: "A")
        XCTAssertEqual(capitalA?.code, 0)
        XCTAssertEqual(capitalA?.shift, true)
        let plus = AXDesktop.keystroke(for: "+")
        XCTAssertEqual(plus?.code, 24)
        XCTAssertEqual(plus?.shift, true)
        XCTAssertEqual(AXDesktop.keystroke(for: "\"")?.code, 39)
        XCTAssertNil(AXDesktop.keystroke(for: "한"))
        XCTAssertNil(AXDesktop.keystroke(for: "é"))
    }
}

final class ViewGridTests: XCTestCase {
    func testGridLinesEveryHundredUnits() {
        let lines = WindowView.gridLines(length: 1000)
        XCTAssertEqual(lines.map(\.units), [100, 200, 300, 400, 500, 600, 700, 800, 900])
        XCTAssertEqual(WindowView.gridLines(length: 1280)[4].pixel, 640)
    }

    func testGridKeepsImageSize() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(ctx.makeImage())
        let gridded = try XCTUnwrap(WindowView.withGrid(image))
        XCTAssertEqual(gridded.width, 320)
        XCTAssertEqual(gridded.height, 200)
    }
}

final class MenuBarTests: XCTestCase {
    func testMenuShortcutsAreWrittenAsKeyActions() {
        XCTAssertEqual(AXDesktop.shortcut(char: "S", modifiers: 0), "cmd+shift+s")
        XCTAssertEqual(AXDesktop.shortcut(char: "n", modifiers: 0), "cmd+n")
        XCTAssertEqual(AXDesktop.shortcut(char: "N", modifiers: 1), "cmd+shift+n")
        XCTAssertEqual(AXDesktop.shortcut(char: "F", modifiers: 4 | 8), "ctrl+shift+f")
        XCTAssertEqual(AXDesktop.shortcut(char: "w", modifiers: 2), "cmd+alt+w")
        XCTAssertEqual(AXDesktop.shortcut(char: ",", modifiers: nil), "cmd+,")
        XCTAssertNil(AXDesktop.shortcut(char: nil, modifiers: 0))
        XCTAssertNil(AXDesktop.shortcut(char: "", modifiers: 0))
        XCTAssertNil(AXDesktop.shortcut(char: "\u{F702}", modifiers: 0), "arrow-key glyphs are not keys we can name")
    }

    func testModelNumbersOutOfRangeAreRejected() {
        for json in [#"{"action":"click_at","x":1e300,"y":2}"#, #"{"action":"drag","x":1,"y":2,"x2":-5e9,"y2":4}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(Action.self, from: Data(json.utf8)), json)
        }
    }
}

@MainActor
final class AgentCursorMotionTests: XCTestCase {
    func testGlideTimeGrowsWithDistanceWithinBounds() {
        XCTAssertEqual(AgentCursor.glideDuration(distance: 0), 0.12, accuracy: 1e-9)
        XCTAssertEqual(AgentCursor.glideDuration(distance: 300), 0.22, accuracy: 1e-9)
        XCTAssertEqual(AgentCursor.glideDuration(distance: 5000), 0.35, accuracy: 1e-9, "capped across screens")
        XCTAssertLessThan(AgentCursor.glideDuration(distance: 100), AgentCursor.glideDuration(distance: 400))
    }

    func testEaseOutStartsFastAndLandsGently() {
        XCTAssertEqual(AgentCursor.easeOut(0), 0)
        XCTAssertEqual(AgentCursor.easeOut(1), 1)
        XCTAssertEqual(AgentCursor.easeOut(2), 1, "clamped")
        XCTAssertGreaterThan(AgentCursor.easeOut(0.25), 0.5, "most of the way early")
        let lastStep = AgentCursor.easeOut(1) - AgentCursor.easeOut(0.9)
        let firstStep = AgentCursor.easeOut(0.1) - AgentCursor.easeOut(0)
        XCTAssertLessThan(lastStep, firstStep / 10, "slow arrival")
    }
}
