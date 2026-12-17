#if os(macOS)
import AppKit
import XCTest
import SkydiveKit
import SkydiveMac

/// The host blocklist must cover every app the core treats as sensitive
/// (core/crates/skydive-core/src/safety.rs, SENSITIVE_APPS).
final class BlocklistTests: XCTestCase {
    func testSensitiveAppsAreBlocked() {
        let bundleIds = [
            "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
            "org.alacritty", "com.github.wez.wezterm", "com.mitchellh.ghostty", "co.zeit.hyper",
            "com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.shortcuts",
            "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password",
            "com.bitwarden.desktop", "com.dashlane.dashlanephonefinal", "com.lastpass.LastPass",
            "com.apple.systempreferences", "com.apple.ActivityMonitor", "com.apple.Console",
            "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.vscodium", "com.todesktop.230313mzl4w4u92",
            "dev.zed.Zed", "com.jetbrains.intellij", "com.jetbrains.pycharm", "com.jetbrains.rustrover",
            "com.google.android.studio", "com.google.android.studio-EAP", "com.sublimetext.4", "com.panic.Nova",
        ]
        for id in bundleIds { XCTAssertTrue(AXDesktop.isBlocked(bundleId: id), id) }
        for id in ["com.google.Chrome", "com.apple.Notes", "com.apple.TextEdit", "com.apple.finder"] {
            XCTAssertFalse(AXDesktop.isBlocked(bundleId: id), id)
        }
    }

    /// `open_app` refuses Open Skydive itself, by bundle id or by this process's pid.
    func testOwnAppIsRefused() {
        XCTAssertTrue(AXDesktop.isOwnApp(bundleId: "dev.falconeyes.openskydive", pid: 1, ownPid: 99))
        XCTAssertTrue(AXDesktop.isOwnApp(bundleId: nil, pid: 99, ownPid: 99))
        XCTAssertTrue(AXDesktop.isOwnApp(bundleId: "com.apple.TextEdit", pid: getpid()))
        XCTAssertFalse(AXDesktop.isOwnApp(bundleId: "com.apple.TextEdit", pid: 1, ownPid: 99))
        XCTAssertFalse(AXDesktop.isOwnApp(bundleId: nil, pid: nil, ownPid: 99))
        XCTAssertEqual(AXDesktop.ownBundleId, LocalSettings.defaultsDomain)
    }

    /// The floating bar drops events carrying the desktop's tag (`FloatingBarPanel.sendEvent`), so
    /// agent keystrokes never reach its text field.
    func testSyntheticEventTag() throws {
        XCTAssertTrue(AXDesktop.isSynthetic(sourceUserData: AXDesktop.syntheticEventTag))
        XCTAssertFalse(AXDesktop.isSynthetic(sourceUserData: 0))
        XCTAssertFalse(AXDesktop.isSynthetic(sourceUserData: nil))

        for keyDown in [true, false] {
            let cg = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0x24, keyDown: keyDown))
            XCTAssertFalse(AXDesktop.isSynthetic(try XCTUnwrap(NSEvent(cgEvent: cg))))
            cg.setIntegerValueField(.eventSourceUserData, value: AXDesktop.syntheticEventTag)
            XCTAssertTrue(AXDesktop.isSynthetic(try XCTUnwrap(NSEvent(cgEvent: cg))))
        }
        let click = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                          mouseCursorPosition: .zero, mouseButton: .left))
        click.setIntegerValueField(.eventSourceUserData, value: AXDesktop.syntheticEventTag)
        XCTAssertTrue(AXDesktop.isSynthetic(try XCTUnwrap(NSEvent(cgEvent: click))))
    }
}
#endif
