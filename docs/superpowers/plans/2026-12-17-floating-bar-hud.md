# Floating Bar HUD Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the developer HUD window with a floating glass bar (six states), a menu bar item, an Activity log window and a Settings window, without the bar ever taking focus from the app the agent drives.

**Architecture:** Platform-independent state lives in SkydiveKit (`AgentActivity` reducer, `ConfirmGate`, a settings fingerprint) and is unit tested. AppKit/SwiftUI pieces live in SkydiveMac (pure layout math, tested) and the SkydiveApp target (panel, views, scenes). `HUDModel` stays the single source of truth and feeds `AgentActivity` from `LiveEvent`s.

**Tech Stack:** Swift 6.4 / SwiftPM, SwiftUI (`glassEffect`, `GlassEffectContainer`, `MenuBarExtra`, `Settings`, `symbolEffect`), AppKit (`NSPanel`, `NSHostingView`, `NSHapticFeedbackManager`), AVFoundation (mic level), XCTest.

**Spec:** `docs/superpowers/specs/2026-12-17-floating-bar-hud-design.md` (visual reference: `docs/superpowers/specs/2026-12-17-floating-bar-hud-mockups.html`).

## Global Constraints

- Package minimum stays `.macOS(.v13)`. Liquid Glass only behind `if #available(macOS 26, *)`; below it `.ultraThinMaterial` + hairline stroke + shadow.
- No changes to the Rust core or the NDJSON protocol.
- The bar never activates the app. `canBecomeKey` is true only while the expanded text field is being edited.
- Confirm: Deny is the default and visually primary; no key equivalents; Return/Escape do nothing; Allow ignores clicks for the first 600 ms; every path resolves exactly once.
- Typed text is never shown: a `type` step reads "글자 입력 (N자)".
- Timings: done shows ~4 s, paused 3 s, then idle. Mic level throttled to ~30 Hz. Bar sits 16 pt above the Dock (bottom of the visible frame).
- Copy (Korean, verbatim): "화면 보는 중", "생각하는 중", "기다리는 중", "멈췄어요 · 이어서 말하면 계속해요", "새 대화부터 적용돼요", "앱을 다시 열면 적용돼요", "N단계 · X초", counter "N단계".
- Failure reason string shared by host and HUD: `"covered by the Open Skydive bar"`.
- Existing defaults keys keep their names; new keys: `BarPlacement` (`"bottom"`/`"top"`, default bottom), `BarShowWhenIdle` (Bool, default true).
- Commit after each task with the trailer `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`; never commit `dist/`, `.build/`, logs.

## Review Focus

1. Target app on a secondary display: the bar appears on that display's visible frame, not the main one (Task 5 test `testFrameUsesGivenScreen`).
2. A new command, Stop or takeover while a confirm is open: the gate resolves `false` once and the bar leaves confirm (Task 2 test `testWithdrawThenAnswerIsNoOp`, Task 1 test `testConfirmWithdrawnLeavesConfirm`).
3. Very long element labels or transcripts: titles are truncated to 40 characters with "…" so the bar does not grow off screen (Task 1 test `testLongLabelIsTruncated`).
4. The agent exits or errors mid-command: the bar shows the error phase, then returns to idle on expiry, and the next command works (Task 1 test `testAgentExitedShowsError`).
5. A `type` action's text never reaches the bar, even inside a failure message (Task 1 test `testTypeStepHidesText`).

---

### Task 1: `AgentActivity` reducer

**Files:**
- Create: `mac/Sources/SkydiveKit/AgentActivity.swift`
- Test: `mac/Tests/SkydiveKitTests/AgentActivityTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public enum BarPhase: Equatable, Sendable { case idle, listening, acting, confirm, done(ok: Bool), paused, error }
  public struct ActivityStep: Equatable, Sendable, Identifiable {
      public enum Status: Equatable, Sendable { case done, failed }
      public let id: String; public let title: String; public let status: Status; public let tookMs: UInt64
  }
  public struct PendingConfirm: Equatable, Sendable { public let id: String; public let question: String; public let reason: String }
  public enum FixLink: Equatable, Sendable { case accessibility, screenRecording }
  public struct AgentActivity: Equatable, Sendable {
      public static let coveredByBarReason = "covered by the Open Skydive bar"
      public private(set) var phase: BarPhase          // starts .idle
      public private(set) var line: String             // current one-line status
      public private(set) var command: String          // last command sent
      public private(set) var transcript: String       // live transcript while listening
      public private(set) var steps: [ActivityStep]    // this command's executed steps
      public private(set) var stepNumber: UInt32       // last executed step number
      public private(set) var summary: String?
      public private(set) var elapsedMs: UInt64?       // command sent -> finished
      public private(set) var firstActionMs: UInt64?   // from .metrics
      public private(set) var confirm: PendingConfirm?
      public private(set) var coveredByBar: Bool       // placement rule: true until phase returns to .idle
      public private(set) var fix: FixLink?            // set with .error when a permission is missing
      public init()
      public mutating func startListening()
      public mutating func heard(_ text: String)
      public mutating func stopListening()             // back to the phase before listening (idle unless acting)
      public mutating func commandSent(_ text: String, at: Date)   // clears steps/summary, phase .acting, line "생각하는 중"
      public mutating func apply(_ event: LiveEvent, at: Date, label: (String) -> String?)
      public mutating func confirmRequested(id: String, action: Action, reason: String, label: (String) -> String?)
      public mutating func confirmEnded()              // back to .acting, confirm = nil
      public mutating func fail(_ message: String, fix: FixLink? = nil)   // phase .error, line = message
      public mutating func expire()                    // .done/.paused/.error -> .idle; clears coveredByBar
      public static func title(for action: Action, label: (String) -> String?) -> String
  }
  ```

- [ ] **Step 1: Write the failing tests** in `AgentActivityTests.swift`:
  - `testCommandThenStepsThenDone`: `commandSent("크롬에서 뉴스 눌러줘", at: t0)` → phase `.acting`, line "생각하는 중"; `.observed(...)` → line "화면 보는 중"; `.actionExecuted(id:"a1", step:1, action:.click("e3"), outcome:.success, atMs:0, tookMs:300)` with `label = { $0 == "e3" ? "뉴스" : nil }` → `steps == [ActivityStep(id:"a1", title:"‘뉴스’ 누름", status:.done, tookMs:300)]`, `stepNumber == 1`, line "‘뉴스’ 누름"; `.metrics(Metrics(step:1, ttftMs:200, firstActionMs:380, totalMs:900, actions:1))` → `firstActionMs == 380`; `.finished(summary:"뉴스 페이지를 열었어요", steps:2, ok:true)` at `t0 + 1.2 s` → phase `.done(ok: true)`, `summary` set, `elapsedMs == 1200`.
  - `testTitles`: `title(for:)` gives "‘뉴스’ 누름" (click with label), "요소 누름" (click, no label), "글자 입력 (5자)" for `.typeText("hello")`, "키 cmd+l" for `.key("cmd+l")`, "‹Safari› 여는 중" for `.openApp("Safari")`, "기다리는 중" for `.wait(500)`, "스크롤" for scroll.
  - `testTypeStepHidesText`: a failed `.typeText("secret pw")` step's title and the resulting `line` contain no "secret".
  - `testLongLabelIsTruncated`: a 100-character label yields a title whose label part is 40 characters ending in "…".
  - `testStatePausedThenExpire`: `.state("paused")` while acting → phase `.paused`, line "멈췄어요 · 이어서 말하면 계속해요"; `expire()` → `.idle`.
  - `testConfirmWithdrawnLeavesConfirm`: `confirmRequested(id:"c1", action:.click("e9"), reason:"보내기", label:{_ in "보내기"})` → phase `.confirm`, `confirm?.question == "‘보내기’ 버튼을 누를까요?"`; `apply(.confirmWithdrawn(id:"c1"))` → phase `.acting`, `confirm == nil`.
  - `testCoveredByBarFlag`: a failed click with error `"e3 " + AgentActivity.coveredByBarReason` sets `coveredByBar`; another failure reason does not; `expire()` after done clears it.
  - `testAgentExitedShowsError`: `.agentExited` → phase `.error`, line "에이전트가 종료됐어요"; `expire()` → `.idle`; a following `commandSent` works.
  - `testFailWithFixLink`: `fail("손쉬운 사용 권한이 필요해요", fix: .accessibility)` → phase `.error`, `fix == .accessibility`; `expire()` clears `fix`.
  - `testListeningRoundTrip`: `startListening()` → `.listening`; `heard("뉴스")` → `transcript == "뉴스"`; `stopListening()` → `.idle`. While acting, `stopListening()` returns to `.acting`.

- [ ] **Step 2: Run and see them fail**

  Run: `cd mac && swift test --filter AgentActivityTests`
  Expected: build error "cannot find 'AgentActivity' in scope".

- [ ] **Step 3: Implement `AgentActivity.swift`** with the interface above. `confirmRequested` question: click with label → "‘label’ 버튼을 누를까요?", otherwise `"\(title(for: action)) 할까요?"`. `.state("acting")` from `.idle` keeps the current line; `.state("idle")` while `.acting` with no `finished` yet → `.idle`. `.error(message)` → `fail(message)`. The `.confirmRequested` / `.confirmAnswered` events are ignored here: the confirm state is driven by `confirmRequested(...)` / `confirmEnded()` from the gate. Truncate labels with a private `clip(_:_:)` at 40.

- [ ] **Step 4: Run the tests**

  Run: `cd mac && swift test --filter AgentActivityTests`
  Expected: all pass.

- [ ] **Step 5: Commit** `mac/Sources/SkydiveKit/AgentActivity.swift`, the test file. Message: "HUD: AgentActivity reducer for the floating bar".

### Task 2: `ConfirmGate` (in-bar confirm, replaces `ConfirmDialog` logic)

**Files:**
- Create: `mac/Sources/SkydiveKit/ConfirmGate.swift`
- Test: `mac/Tests/SkydiveKitTests/ConfirmGateTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public final class ConfirmGate: @unchecked Sendable {
      public static let armingDelay: TimeInterval = 0.6
      public init(now: @escaping @Sendable () -> Date = Date.init)
      /// Suspends until answered or withdrawn. `onOpen` runs synchronously when the prompt opens.
      public func ask(id: String, onOpen: @Sendable () -> Void) async -> Bool
      /// Returns false (and does nothing) if no prompt is open, or if approving within `armingDelay`.
      @discardableResult public func answer(_ approved: Bool) -> Bool
      /// Resolves an open prompt with `false`. No-op when none is open.
      public func withdraw()
      public var openId: String? { get }
  }
  ```

- [ ] **Step 1: Write the failing tests**: `testDenyResolvesFalse`, `testAllowAfterArmingResolvesTrue` (injected clock advanced by 0.7 s), `testAllowDuringArmingIsIgnored` (`answer(true)` at +0.3 s returns false and the prompt stays open; then `answer(false)` resolves false), `testWithdrawResolvesFalse`, `testWithdrawThenAnswerIsNoOp` (`answer` returns false after withdraw, `ask` returned false exactly once), `testOpenIdTracksPrompt`.

- [ ] **Step 2: Run and see them fail**: `cd mac && swift test --filter ConfirmGateTests` → "cannot find 'ConfirmGate'".

- [ ] **Step 3: Implement** with an `NSLock`-guarded `CheckedContinuation<Bool, Never>?`, the open id and its open time; resolve by taking the continuation out under the lock and resuming it outside.

- [ ] **Step 4: Run**: same command, all pass.

- [ ] **Step 5: Commit** "HUD: ConfirmGate with arming delay for in-bar confirmation".

### Task 3: Settings fingerprint

**Files:**
- Modify: `mac/Sources/SkydiveKit/LocalSettings.swift`
- Test: `mac/Tests/SkydiveKitTests/ProtocolTests.swift` (next to the existing LocalSettings tests)

**Interfaces:**
- Produces: `public static func agentFingerprint(environment: [String: String] = ProcessInfo.processInfo.environment) -> String` on `LocalSettings`. Covers keys `LLMBaseURL`, `LLMModel`, `LLMAPI`, `ReasoningEffort`, `SSHHost`, `SSHForward`, `KeychainService`, `KeychainAccount` (with their `SKYDIVE_*` env names as in README).

- [ ] **Step 1: Test** `testAgentFingerprintChangesWithSettings`: two environments that differ only in `SKYDIVE_LLM_MODEL` give different fingerprints; identical ones give equal fingerprints; the fingerprint never contains a value of `SKYDIVE_LLM_API_KEY` set in the environment.
- [ ] **Step 2: Run** `swift test --filter testAgentFingerprint` → fails (no such function).
- [ ] **Step 3: Implement** by joining `value(env:key:environment:) ?? ""` for each key with `"\u{1F}"`.
- [ ] **Step 4: Run** → passes.
- [ ] **Step 5: Commit** "Settings fingerprint so a new conversation can restart the agent".

### Task 4: Host changes: bar-covered failures, element labels, mic level

**Files:**
- Modify: `mac/Sources/SkydiveMac/AXDesktop.swift` (click path around line 406-426, scroll path, element lookup near line 499)
- Modify: `mac/Sources/SkydiveMac/VoiceInput.swift:92-113`
- Test: `mac/Tests/SkydiveKitTests/VirtualMouseTests.swift`

**Interfaces:**
- Consumes: `AgentActivity.coveredByBarReason` (Task 1).
- Produces:
  - `public func label(forId id: String) -> String?` on `AXDesktop`: the label of `elementMap[id]` (title, description, value; static texts below via `descendantTexts` as observation does), nil if unknown.
  - `static func barCover(at p: CGPoint) -> Bool` on `AXDesktop`: `VirtualMouse.topWindow(at: p)?.pid == getpid()`.
  - Click failure text when covered by our window: `"\(target) \(AgentActivity.coveredByBarReason)"`. Checked first in the web-content branch (before the AXPress fallback, which is not a user gesture for the page) and in the final "cannot be pressed and is covered" branch; scroll returns `.failure("scroll \(AgentActivity.coveredByBarReason)")` instead of posting any wheel event when `barCover(at:)` is true.
  - `VoiceInput.listen(onPartial:onLevel:onFinal:)` where `onLevel: ((Float) -> Void)? = nil`, and `static func normalizedLevel(rms: Float) -> Float` (dB mapping −50 dB → 0, 0 dB → 1, clamped).

- [ ] **Step 1: Tests**: `testNormalizedLevelBounds` (`normalizedLevel(rms: 0) == 0`, `rms: 1 → 1`, `rms: 0.01` strictly between 0 and 1, monotonic); `testBarCoverIsFalseWhereNoOwnWindow` (`AXDesktop.barCover(at: CGPoint(x: -99999, y: -99999)) == false`).
- [ ] **Step 2: Run** `swift test --filter VirtualMouseTests` → fails to compile.
- [ ] **Step 3: Implement.** In `.click`: when `verifiedClickPoint` returns nil and `barCover(at:)` is true at the element's center, return the covered failure. `onLevel` is computed from the tap buffer's RMS on the audio thread and throttled to one call per 33 ms; existing `listen(onPartial:onFinal:)` call sites keep compiling.
- [ ] **Step 4: Run** `swift test` → all pass (66+ tests).
- [ ] **Step 5: Commit** "Host: report clicks covered by the bar, expose element labels and mic level".

### Task 5: Bar layout math

**Files:**
- Create: `mac/Sources/SkydiveMac/BarLayout.swift`
- Test: `mac/Tests/SkydiveKitTests/BarLayoutTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public enum BarPlacement: String, Sendable { case bottom, top }
  public enum BarLayout {
      public static let edgeInset: CGFloat = 16
      /// AppKit coordinates (bottom-left origin). Centered horizontally in `visibleFrame`;
      /// bottom: content's bottom edge `edgeInset` above `visibleFrame.minY`; top: top edge `edgeInset` below `visibleFrame.maxY`.
      public static func frame(contentSize: CGSize, visibleFrame: CGRect, placement: BarPlacement) -> CGRect
      /// The placement in effect: `.top` while `coveredByBar`, else the user's choice.
      public static func placement(preferred: BarPlacement, coveredByBar: Bool) -> BarPlacement
  }
  ```

- [ ] **Step 1: Tests**: `testBottomCentered` (visible 0,80,1440,820; content 360×56 → x 540, y 96), `testTopCentered` (y = 80+820−16−56), `testFrameUsesGivenScreen` (visible frame at x 1440 → x 1440 + (w−360)/2), `testCoveredForcesTop`.
- [ ] **Step 2: Run** `swift test --filter BarLayoutTests` → fails.
- [ ] **Step 3: Implement**, rounding to whole points.
- [ ] **Step 4: Run** → passes.
- [ ] **Step 5: Commit** "HUD: bar layout math".

### Task 6: Glass, orb and bar views

**Files:**
- Create: `mac/Sources/SkydiveApp/Glass.swift`, `mac/Sources/SkydiveApp/Orb.swift`, `mac/Sources/SkydiveApp/BarView.swift`

**Interfaces:**
- Consumes: `AgentActivity`, `BarPhase`, `ActivityStep`, `PendingConfirm` (Task 1).
- Produces:
  - `extension View { func barGlass<S: Shape>(_ shape: S, tint: Color? = nil) -> some View }`: `glassEffect(.regular.tint(tint).interactive(), in: shape)` on macOS 26+, material fallback below.
  - `struct Orb: View { let phase: BarPhase; let level: Float; let size: CGFloat }`: `AngularGradient` purple → cyan → pink; rotates while `.acting` (`TimelineView(.animation)`); scale `1 + level * 0.25` while `.listening`; tints amber `.confirm`, green `.done(ok: true)`, orange `.done(ok: false)` and `.error`, gray `.idle`/`.paused`; Reduce Motion → no rotation or breathing.
  - `struct BarView: View` with inputs `activity: AgentActivity`, `level: Float`, `expanded: Binding<Bool>`, `typed: Binding<String>`, and callbacks `onTapBar: () -> Void`, `onKeyboard: () -> Void`, `onStop: () -> Void`, `onConfirm: (Bool) -> Void`, `onSubmit: () -> Void`, `onFieldFocus: (Bool) -> Void`, `onNewConversation: () -> Void`, `onFix: (FixLink) -> Void`.
  - The six states per the spec and mockups. On macOS 26+ wrap in `GlassEffectContainer` with `glassEffectID("bar", in: ns)`; below use `matchedGeometryEffect`. `.animation(.spring(duration: 0.35, bounce: 0.2), value: activity.phase)`. Expanded list shows the last 6 steps (`✓` done, `✕` failed, `●` current line), the field, "첫 동작 Xs", and "새 대화". Confirm: Deny button (white, primary) first, Allow second, no `.keyboardShortcut`. Error phase: red-tinted pill with `activity.line` and, when `activity.fix` is set, a "설정 열기" button calling `onFix`. SF Symbols: `mic.fill` with `.symbolEffect(.pulse)` while listening, `checkmark` with `.symbolEffect(.bounce, value: steps.count)`, `waveform` with `.symbolEffect(.variableColor.iterative)`; the step counter uses `.contentTransition(.numericText())`. Accessibility: the bar's label is `activity.line` (or the transcript while listening); confirm posts `NSAccessibility.post(element:notification: .announcementRequested)` with the question.

- [ ] **Step 1: Build** `cd mac && swift build` → succeeds with no warnings in these files.
- [ ] **Step 2: Preview check**: temporarily add `#Preview` blocks for each phase (or a scratch window in the app), render each state, and compare with the mockups file. Remove scratch code.
- [ ] **Step 3: Commit** "HUD: glass bar views and orb".

### Task 7: Floating panel and controller

**Files:**
- Create: `mac/Sources/SkydiveApp/FloatingBar.swift`

**Interfaces:**
- Consumes: `BarView` (Task 6), `BarLayout` (Task 5).
- Produces:
  - `final class FloatingBarPanel: NSPanel`: `styleMask [.borderless, .nonactivatingPanel]`, `isFloatingPanel = true`, `level = .floating`, `collectionBehavior [.canJoinAllSpaces, .fullScreenAuxiliary]`, `hidesOnDeactivate = false`, clear background, `hasShadow = false`; `var allowsKey = false`; `override var canBecomeKey: Bool { allowsKey }`; `canBecomeMain` false.
  - `@MainActor final class FloatingBarController { init(rootView: some View); func show(); func hide(); var isVisible: Bool; func beginEditing(); func endEditing(); func relayout(placement: BarPlacement, screen: NSScreen?) }`. `NSHostingView` content; size from `fittingSize`; frame from `BarLayout.frame`, animated (`NSAnimationContext`, 0.25 s) and anchored so it grows away from its edge. `beginEditing` sets `allowsKey = true` and `makeKey()`; `endEditing` sets it false and `resignKey()`.
  - Screen choice helper: the screen containing the target app's focused window frame (via `AXDesktop.focusedWindowFrame(pid:)`, converted to AppKit coordinates), else `NSScreen.main`.

- [ ] **Step 1: Build** `swift build` → succeeds.
- [ ] **Step 2: Commit** "HUD: non-activating floating panel".

### Task 8: Wire `HUDModel` to the bar

**Files:**
- Modify: `mac/Sources/SkydiveApp/SkydiveApp.swift` (HUDModel, ConfirmDialog removal, voice hooks, newConversation)

**Interfaces:**
- Consumes: Tasks 1 to 7.
- Produces on `HUDModel`: `@Published var activity = AgentActivity()`, `@Published var level: Float = 0`, `@Published var expanded = false`, `@Published var barHidden = false`, and methods `tapBar()`, `openKeyboard()`, `fieldFocusChanged(_ focused: Bool)`, `submitTyped()`, `answerConfirm(_ approved: Bool)`, `openFix(_ link: FixLink)`.

- [ ] **Step 1: Feed `activity`**: in `handle(_:)` call `activity.apply(ev, at: Date(), label: desktop.label(forId:))` on the main actor; `toggleListening`/`heardPartial`/`voiceFinished` call `startListening` / `heard` / `stopListening`; `run()` calls `commandSent`; agent-start failures and tunnel failures call `fail(message)`; missing Accessibility calls `fail("손쉬운 사용 권한이 필요해요", fix: .accessibility)`. `openFix(_:)` opens `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` / `?Privacy_ScreenCapture`. Schedule `expire()` 4 s after `.done`, 3 s after `.paused` and `.error` (cancel when a new command starts).
- [ ] **Step 2: Confirm through `ConfirmGate`**: the `ConfirmHandler` calls `gate.ask(id:onOpen:)`; `onOpen` hops to main, calls `activity.confirmRequested`, shows the bar if hidden, plays `NSSound(named: "Funk")`, performs `NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)`. `.confirmWithdrawn`, `stop()`, takeover and a new final utterance call `gate.withdraw()`; any resolution calls `activity.confirmEnded()`. Delete `ConfirmDialog`. Keep `confirmLaunchTask` as `NSAlert`.
- [ ] **Step 3: Clicks and typing**: `tapBar()` follows the spec's per-state table. `fieldFocusChanged(true)` while acting sends `live.userActivity("keyboard")` first, then `controller.beginEditing()`. `submitTyped()` ends editing, re-activates `targetApp`, sets `task` and calls `run()`.
- [ ] **Step 4: Placement**: after each `activity` change call `controller.relayout(placement: BarLayout.placement(preferred: storedPlacement, coveredByBar: activity.coveredByBar), screen: targetScreen())`. Hide the bar in `.idle` when `BarShowWhenIdle` is false (⌥Space and confirm still show it).
- [ ] **Step 5: Mic level**: pass `onLevel` to `voice.listen`, publish to `level` on the main actor; reset to 0 when listening stops.
- [ ] **Step 6: New conversation restarts on changed settings**: store `LocalSettings.agentFingerprint(environment: Self.appEnvironment)` in `startAgent`; `newConversation()` calls `dropAgent()` instead of `live.reset()` when it differs.
- [ ] **Step 7: Verify** `swift build && swift test` → all pass; `bash scripts/e2e.sh` → exit 0.
- [ ] **Step 8: Commit** "HUD: drive the floating bar from the live session".

### Task 9: App shell: menu bar, Activity log, Settings

**Files:**
- Create: `mac/Sources/SkydiveApp/MenuBar.swift`, `mac/Sources/SkydiveApp/ActivityLogView.swift`, `mac/Sources/SkydiveApp/SettingsView.swift`
- Modify: `mac/Sources/SkydiveApp/SkydiveApp.swift` (`@main` scenes, `AppDelegate`, remove `HUDView`)

**Interfaces:**
- Consumes: `HUDModel` (Task 8), `FloatingBarController` (Task 7).
- Produces: scenes `MenuBarExtra("Open Skydive", systemImage: "sparkles")` (`.menu` style) with: state line, Accessibility / Screen Recording / LLM / tunnel status (from `model.status`), "새 대화", "활동 로그 열기…" (`openWindow(id: "log")` + `NSApp.activate`), "Enable screen watching" (only when off), "설정…" (`SettingsLink`, ⌘,), "바 숨기기" / "바 보이기", "종료"; `Window("활동 로그", id: "log")` showing the log (moved from `HUDView`, monospaced, selectable, auto-scroll); `Settings { SettingsView() }` with `@AppStorage` for `SendScreenshot`, `UseSystemCursor`, `LLMBaseURL`, `LLMModel`, `LLMAPI`, `ReasoningEffort`, `SSHHost`, `SSHForward`, `KeychainService`, `KeychainAccount`, `BarPlacement`, `BarShowWhenIdle`, with the footnotes "새 대화부터 적용돼요" (LLM/SSH/Keychain group) and "앱을 다시 열면 적용돼요" (screenshot/cursor group). The API key is never shown or edited here (Keychain only; link to the README setup section).
- `AppDelegate.applicationDidFinishLaunching`: `NSApp.setActivationPolicy(.accessory)`, create the `FloatingBarController` with `BarView` bound to the shared `HUDModel`, register `HotKey`, call `model.onLaunch()`. `applicationShouldTerminateAfterLastWindowClosed` returns false.

- [ ] **Step 1: Build** `swift build` → succeeds.
- [ ] **Step 2: Build the app** `bash scripts/build-app.sh --install`, relaunch it (`osascript -e 'quit app id "dev.falconeyes.openskydive"'`, then `open ~/Applications/Open\ Skydive.app`) and check `~/Library/Logs/OpenSkydive.log` shows the status line and `pointer: agent cursor`.
- [ ] **Step 3: Commit** "HUD: menu bar item, activity log and settings windows".

### Task 10: Manual pass, docs, screenshots

**Files:**
- Modify: `README.md` (기능 소개, 사용법 HUD section, 설정 table rows for `BarPlacement` and `BarShowWhenIdle`), `mac/README.md`, `docs/ARCHITECTURE.md` (HUD paragraph)
- Create: `docs/images/bar-*.png` (six states)

- [ ] **Step 1: Manual pass on the installed app** (ask the user before driving their real apps): each of the six states; Reduce Motion on; VoiceOver reads the bar; typing in the expanded field while acting pauses the agent, and a following typing command lands in the target app, not the bar; a click target near the bottom edge moves the bar to the top; the bar follows the target app to a second display.
- [ ] **Step 2: Screenshots** of the six states into `docs/images/`, referenced from README.
- [ ] **Step 3: Docs**: update the files above. Korean prose over ~1,000 characters goes through humanize-korean; English over ~300 words through humanizer.
- [ ] **Step 4: Verify** `cd mac && swift test` and `bash scripts/e2e.sh` pass.
- [ ] **Step 5: Commit** "Docs: floating bar HUD".
