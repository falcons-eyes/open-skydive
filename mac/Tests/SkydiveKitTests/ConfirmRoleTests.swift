#if os(macOS)
import XCTest
import SkydiveKit
@testable import SkydiveMac

/// The confirm prompt names a click target's role only from a fixed allowlist: an app can set its
/// raw AXRole to any text.
final class ConfirmRoleTests: XCTestCase {
    func testAllowlistedRolesAreCompact() {
        XCTAssertEqual(AXDesktop.displayRole("AXButton"), "button")
        XCTAssertEqual(AXDesktop.displayRole("AXLink"), "link")
        XCTAssertEqual(AXDesktop.displayRole("AXTextField"), "textfield")
    }

    func testOtherRolesArePlaceholder() {
        XCTAssertEqual(AXDesktop.displayRole("AXButton  Cancel (safe) …"), AgentActivity.unknownRole)
        XCTAssertEqual(AXDesktop.displayRole("AXButton\u{202E}"), AgentActivity.unknownRole)
        XCTAssertEqual(AXDesktop.displayRole("AXCustomWidget"), AgentActivity.unknownRole)
        XCTAssertEqual(AXDesktop.displayRole(""), AgentActivity.unknownRole)
    }
}
#endif
