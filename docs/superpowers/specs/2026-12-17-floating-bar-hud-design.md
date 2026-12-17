# Floating bar HUD: design

Date: 2026-12-17. Status: draft, waiting for approval.

## Intent

The Mac client is a developer window today: a text field, Run/Stop, a status dot, a monospaced
log and a status line in one 520×300 window (`HUDView` in
`mac/Sources/SkydiveApp/SkydiveApp.swift`). The repo is public and about to be promoted. The
client should feel like an ambient voice agent in the spirit of OpenAI's Skydive: a small glass
bar that floats over whatever the user is doing, listens, shows what the agent is doing, and gets
out of the way. It should use native macOS frameworks as far as they go.

The user picked the layout (a floating bar at the bottom center) and approved the six states
below from browser mockups.

## Goals

- One floating glass bar, bottom center, that morphs between six states:
  1. Idle: a small pill with a dimmed orb and a `⌥ Space` hint. A click or ⌥Space starts
     listening.
  2. Listening: the orb breathes with the microphone level; the live transcript grows next to
     it, with a small level meter.
  3. Acting: one line saying what the agent is doing now ("뉴스 링크 누르는 중"), the spoken
     command under it, a step counter and a Stop button. The protocol carries no planned total,
     so the counter shows the current step only ("2단계"), not the mockup's "2 / 3" *(builder
     check; our call)*. The button has no ⌘. shortcut: the panel is never key while acting, and a
     global ⌘. would take the key from the target app. Any click or key outside the bar still
     pauses the agent, as today.
  4. Confirm: replaces the `NSAlert` confirm dialog. Amber orb, a question ("'보내기' 버튼을
     누를까요?"), the reason, and two buttons. Deny is the default and the primary-looking
     button, as today.
  5. Expanded: clicking the bar grows it upward. It lists this conversation's steps (✓ done,
     ● running, ✕ failed) with timings, a text field to type a command or correction, and the
     time to first action.
  6. Done: a green orb with the core's summary and "N단계 · X초" for about 4 s, then back to
     idle.
- A menu bar item (SwiftUI `MenuBarExtra`) holding what the old window's status line and buttons
  did: state, Accessibility / Screen Recording / LLM / tunnel status, "새 대화", "활동 로그 열기…",
  "Enable screen watching", "설정… ⌘,", "바 숨기기/보이기", "종료".
- The old window's log, kept as an Activity log window opened from the menu.
- A standard Settings window (SwiftUI `Settings` scene) for the existing defaults keys.
- Liquid Glass (`glassEffect`, `GlassEffectContainer`, `glassEffectID` morphing) on macOS 26+,
  a material fallback below. The package minimum stays macOS 13.

## Non-goals

- OpenAI's name, logo or exact screens. The look is our own: a conic purple/cyan/pink orb, glass,
  the purple agent cursor that already exists.
- Siri / Shortcuts / Spotlight actions (App Intents). `scripts/build-app.sh` assembles the bundle
  by hand and does not run the App Intents metadata step; that is a follow-up.
- Changes to the Rust core or the NDJSON protocol.
- A chat-style transcript of the model's reasoning.

## Anti-goals (would make this a failure even if it works)

- The bar steals focus from the target app. Keystrokes the agent posts go to the active
  app's key window. If clicking the bar activated Open Skydive or left the bar as key window,
  typed text would land in the bar.
- The confirm prompt can be approved by accident by a keystroke meant for another app, by a
  click that was already on its way, or by the agent itself.
- The bar covers what the agent needs to click. The bar must stay out of the way of the
  target; the hit test in `AXDesktop.verifiedClickPoint` refuses a click that the bar covers, so a
  badly placed bar turns into failed clicks.
- Motion that ignores "Reduce motion", or a bar VoiceOver cannot read.

## Approaches

1. SwiftUI views in an AppKit `NSPanel` (picked). A borderless, non-activating, floating
   panel hosts a SwiftUI view. The panel never activates the app, joins all Spaces and sits over
   full-screen apps. SwiftUI gives Liquid Glass morphing, SF Symbols effects and animations for
   free. It needs a small amount of AppKit glue.
2. Pure SwiftUI window scene (`Window` with `.windowStyle(.plain)`, `.windowLevel(.floating)`).
   Least code, but clicking it activates the app and takes focus from Chrome (anti-goal 1), and
   the window modifiers need macOS 15. Dropped.
3. Everything in AppKit. Full control, but every state transition is hand-built animation
   (`NSGlassEffectView`, layers). Several times the code for the same result. Dropped.

The user picked approach 1.

## Design

### Structure

New files in `mac/Sources/SkydiveApp/` (the app target), `HUDModel` stays the single source of
truth:

- `FloatingBar.swift`: `FloatingBarPanel` (`NSPanel` subclass) and `FloatingBarController` that
  owns it, positions it and resizes it to the SwiftUI content.
- `BarView.swift`: the SwiftUI bar, one view per state, plus the orb.
- `Glass.swift`: a `barGlass(_:)` modifier: `glassEffect(.regular.interactive(), in: shape)` inside a
  `GlassEffectContainer` on macOS 26+, `.ultraThinMaterial` + hairline stroke + shadow below.
  Guarded with `if #available(macOS 26, *)`.
- `MenuBar.swift`, `SettingsView.swift`, `ActivityLogView.swift` (the current `HUDView`, moved and
  trimmed).

Platform-independent state logic goes in SkydiveKit so it can be unit tested on any host:

- `AgentActivity` (new, `SkydiveKit/AgentActivity.swift`): a value type with a
  `mutating func apply(_ event: LiveEvent)` and inputs for listening, partial transcript,
  confirm requested/answered and timer expiry. It produces the bar state
  (`idle · listening · acting · confirm · done`), the step list
  (`[Step(id, title, status, tookMs)]`), the current line, step counter, summary, and the
  first-action time. `expanded` is a separate view flag, not a state.

### The panel

- `styleMask: [.borderless, .nonactivatingPanel]`, `isFloatingPanel = true`,
  `level = .floating`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`,
  `hidesOnDeactivate = false`, clear background, no system shadow (SwiftUI draws it).
- `canBecomeKey` is true only while the expanded text field is being edited, so typing works.
  When the user submits (or presses Escape, or the panel loses focus), the panel resigns key and
  the target app is re-activated before the utterance goes out. That keeps `targetApp` /
  `focusTargetIfNeeded` behavior as it is today.
- Editing while the agent acts pauses it *(builder check; our call)*. `focusTargetIfNeeded`
  only fires when this app is frontmost, which a non-activating panel never is, and the global
  `InputMonitor` never sees keys typed into our own panel. So focusing the field while acting
  sends `user_activity("keyboard")` first, exactly like typing elsewhere; submitting then sends
  the correction as a new final utterance, which re-plans. The agent never types while the field
  is key.
- Position: bottom center of the visible frame of the screen the target app's front window is on,
  16 pt above the Dock. It animates its frame to fit the SwiftUI content (`sizeThatFits`), growing
  upward, anchored at the bottom center.
- Stay out of the agent's way *(builder check; our call)*. The bar cannot move *before* a click
  without an awaited hook in the action path, so the rule works after the fact:
  - `AXDesktop.verifiedClickPoint` already refuses a coordinate click the bar covers. Its failure
    message gains a distinct reason when the covering window belongs to this process ("covered by
    the Open Skydive bar"), via `VirtualMouse.topWindow(at:).pid == own pid`.
  - The scroll path never scrolls this process's windows: when the top window at the point is
    ours, it returns that same failure instead of falling through to a real wheel event.
  - On that failure (`actionExecuted` with that reason) the controller moves the bar to the top
    center of the screen for the rest of the command, and back to the bottom when idle. The model
    sees the failed step and retries on its next turn.
  - AXPress clicks are unaffected (they do not use coordinates).
  These are the only changes to `AXDesktop`.
- `sharingType` stays default; the screen watcher already excludes the app's own windows.

### Clicks, per state *(builder check; our call)*

| State | Click on the bar | Other ways in |
|---|---|---|
| Idle | starts listening | a small keyboard button at the pill's right end opens the expanded view with the field focused (no microphone, VoiceOver, or typing out of habit) |
| Listening | stops listening and sends what was heard | ⌥Space does the same |
| Acting | expands / collapses | Stop button pauses |
| Confirm | only the two buttons react | none |
| Done / paused / error | expands (to read the steps or retry) | none |

The expanded view always has the text field; Escape or a click outside collapses it.

### States, from today's events

- `listening` from `HUDModel.listening`; transcript from `heard`.
- `acting` from `state: acting`. The current line and step titles come from `actionExecuted`:
  click / scroll use the element's label from the latest observation (new public
  `AXDesktop.label(forId:)`, which reads the same `elementMap`), e.g. "‘뉴스’ 누름"; `type` shows
  "글자 입력 (N자)" (never the text: it may be private and the log already hides it); `key` shows
  the combo; `open_app` "‹앱› 여는 중"; `wait` "기다리는 중". While the model is between actions
  the line is "화면 보는 중" (after `observed`) or "생각하는 중".
- `confirm` while a confirm request is open (below).
- `done` on `finished`, with `summary`, `steps` and the elapsed time since the final utterance;
  `ok == false` shows an orange orb and the summary.
- `paused` (user took over / Stop) shows "멈췄어요 · 이어서 말하면 계속해요" for 3 s, then idle.
- Errors (`error`, agent exited, tunnel down, Accessibility not allowed) show a red-tinted pill
  with one line and, for permissions, a button that opens the right System Settings pane.

### Confirm inside the bar

`LiveSession.ConfirmHandler` is already `async`. `ConfirmDialog` is replaced by a
`BarConfirm` that stores a `CheckedContinuation<Bool, Never>` and shows the confirm state.

- Deny resolves `false`, Allow resolves `true`. Withdrawal (`confirmWithdrawn`, Stop, takeover,
  a new final utterance) resolves `false` and returns the bar to its previous state. Every path
  resolves the continuation exactly once.
- No keyboard path to Allow: the panel is not key, buttons get no key equivalents, Return and
  Escape do nothing. Deny is the visually primary button.
- Arming delay: Allow ignores clicks for the first 600 ms after the prompt appears, so a
  click already on its way cannot approve.
- The agent cannot press it: the bar lives in this process, and `AXDesktop` only reads and acts
  on the target app (never this process's pid).
- When the bar is hidden by the user, a confirm request still shows it.
- Sound (`NSSound` "Funk") and a haptic tap (`NSHapticFeedbackManager`, `.alignment`) when it
  appears.

### The orb and motion

- Orb: an `AngularGradient` (purple → cyan → pink) in a circle, slowly rotating while acting
  (`TimelineView(.animation)`), a soft glow (`shadow`), and a scale driven by the mic level while
  listening. Tints: amber for confirm, green for done, orange for failed, gray for idle.
- Mic level: `VoiceInput` gains an `onLevel: (Float) -> Void` (RMS of each tap buffer, smoothed,
  0…1, throttled to ~30 Hz) and calls it from the existing `installTap`.
- Morphing between states uses `glassEffectID` + a shared `@Namespace` on macOS 26+, and
  `matchedGeometryEffect` + `.animation(.spring)` below. Text changes use
  `.contentTransition(.numericText())` for counters and `.transition(.opacity)` for lines.
- SF Symbols with `symbolEffect` (`.pulse` on the mic while listening, `.bounce` on the
  checkmark when a step completes, `.variableColor` on `waveform`).
- `@Environment(\.accessibilityReduceMotion)`: no rotation, no breathing, crossfades only.
- VoiceOver: the bar is one accessibility element with a label equal to its current line; the
  buttons keep their own labels; confirm posts an announcement.

### App shell

- Activation policy `.accessory` (no Dock icon), as an ambient agent. The Activity log and
  Settings windows activate the app when opened.
- `@main` scenes: `MenuBarExtra("Open Skydive", systemImage: …)` (`.menu` style),
  `Window("활동 로그", id: "log")`, `Settings { SettingsView() }`. The panel is created by the
  app delegate at launch.
- ⌥Space (`HotKey`, unchanged) toggles listening and shows the bar if hidden.
- Settings: Send screenshots (`SendScreenshot`), Use system cursor (`UseSystemCursor`), LLM base
  URL / model / API (`LLMBaseURL`, `LLMModel`, `LLMAPI`), reasoning effort, SSH host/forward,
  Keychain service/account. Same keys as today (README "설정 한눈에 보기"). When they apply
  *(builder check; our call)*: LLM, reasoning, SSH and Keychain settings apply when the agent
  restarts, and "새 대화" restarts the agent (instead of sending `reset`) if any of those changed
  since it started; the window says "새 대화부터 적용돼요". `SendScreenshot` and `UseSystemCursor`
  are read when the desktop driver is created, so they say "앱을 다시 열면 적용돼요". Two new
  settings: "바 위치" (bottom / top) and "Show bar when idle" (`BarShowWhenIdle`, default on).
- Launch-argument task confirmation (`confirmLaunchTask`) stays a modal `NSAlert`.

### What stays the same

`LiveSession`, `AgentBridge`, `ScreenWatcher`, `InputMonitor`, the tunnel, the log file and its
redaction, `AgentCursor` and the hotkey. `AXDesktop` changes only as described above (the
"covered by the Open Skydive bar" reason and `label(forId:)`), and the voice pipeline only gains
the level callback.

## Visual reference

The approved browser mockups are saved next to this file:
`2026-12-17-floating-bar-hud-mockups.html` (layout choice and the six states).

## Testing

- Unit tests for `AgentActivity` in `SkydiveKitTests`: event sequences → state, step list,
  counter, done/paused/error transitions, confirm open/withdrawn, `type` never exposing text.
- Unit test for the placement rule: an `actionExecuted` failure with the "covered by the Open
  Skydive bar" reason moves the bar to the top until idle; other failures do not.
- Unit tests for `BarConfirm`: deny, allow, withdraw, double resolve is a no-op, arming delay.
- `swift test`, `scripts/e2e.sh` stay green.
- Manual pass on the installed app: each of the six states, Reduce Motion on, VoiceOver reads the
  bar, typing in the expanded field then running a typing command (text lands in the target, not
  the bar), the bar moving away from a click target near the bottom.
- Screenshots of the six states for the README.

## Left to the builder

Exact sizes, spacing, fonts and timings; the morph and spring parameters; the menu bar icon;
how `FloatingBarController` measures SwiftUI content; how the step list caps its length
(suggest the last 6 steps, scrolling); file split inside the app target.
