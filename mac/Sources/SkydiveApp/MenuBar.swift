// The menu bar item's menu: what the old developer window's status line and buttons did.
#if os(macOS)
import AppKit
import SwiftUI
import SkydiveKit

/// Content of `MenuBarExtra` in `.menu` style: every `Text` becomes a disabled item, every
/// `Button` an item. Nothing here activates the app except opening a window the user asked for.
struct MenuBarContent: View {
    /// Also how the model recognizes this menu when it opens (`isStatusMenu`).
    static let logItemTitle = "활동 로그 열기…"

    @ObservedObject var model: HUDModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(stateLine)
        Divider()
        ForEach(model.statusLines, id: \.self) { Text($0) }
        Divider()
        Button("새 대화") { model.newConversation() }
            .disabled(model.acting)
        Button(Self.logItemTitle) {
            model.logWindowWanted = true
            openWindow(id: ActivityLogView.windowId)
            // An accessory app's window opens behind the active app unless the app activates.
            NSApp.activate(ignoringOtherApps: true)
        }
        if !model.screenWatching {
            Button("Enable screen watching") { model.enableScreenWatching() }
        }
        Divider()
        SettingsMenuItem()
        Button(model.barHidden ? "바 보이기" : "바 숨기기") { model.barHidden.toggle() }
        Divider()
        Button("종료") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    /// Whether `menu` is this menu bar item's menu: the only menu with the log item. The bar
    /// field's context menu, the Settings pickers and the main menu don't have it.
    static func isStatusMenu(_ menu: NSMenu) -> Bool {
        menu.items.contains { $0.title == logItemTitle }
    }

    /// The bar's line, or what the bar says when it has none (idle, listening).
    private var stateLine: String {
        if !model.activity.line.isEmpty { return model.activity.line }
        switch model.activity.phase {
        case .listening: return "듣고 있어요"
        case .done: return "끝났어요"
        default: return "대기 중 · 말하려면 ⌥Space"
        }
    }
}

/// "설정…": opens the Settings window and brings it forward.
private struct SettingsMenuItem: View {
    var body: some View {
        if #available(macOS 14, *) {
            SettingsOpener()
        } else {
            Button("설정…") {
                // The app must be active first, or the window opens behind the frontmost app.
                NSApp.activate(ignoringOtherApps: true)
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
            .keyboardShortcut(",")
        }
    }
}

/// macOS 14+: the `openSettings` action `SettingsLink` uses, in a plain button so the app can
/// activate before the window opens (a `SettingsLink` item runs no code of ours).
@available(macOS 14, *)
private struct SettingsOpener: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("설정…") {
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        }
        .keyboardShortcut(",")
    }
}
#endif
