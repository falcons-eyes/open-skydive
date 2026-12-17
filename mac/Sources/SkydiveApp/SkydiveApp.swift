// Floating HUD for open-skydive (macOS only). On other platforms this target just prints a notice.
//
// Live mode (docs/LIVE.md, protocol v0.3): one skydive-agent process and one LiveSession stay
// alive for the whole app session. Every command is an `utterance`; the core keeps a single
// timeline, so follow-ups ("그다음 mac 폴더 열어줘") work and a new command while the agent acts
// simply re-plans (that is the interrupt).
//
// Voice: click the idle bar or press ⌥Space anywhere and speak (Korean by default). The first
// partial transcript is sent at once as `utterance{final:false}` so the core can prefill the
// screen while you are still talking; the full transcript follows as `final:true` when you stop
// (~0.7 s of silence, Settings). Typed commands are sent as `final:true`.
//
// Taking back control: Stop, or simply moving the mouse / typing in another app while the agent
// acts, sends `user_activity`; the agent pauses but keeps its context. "새 대화" sends
// `reset`. Quitting shuts the agent down.
//
// Screen watching (optional, needs Screen Recording): a 4 fps capture of the main display gives
// observations their changed regions and lets the host wait until a page has settled.
//
// The floating bar (FloatingBar.swift, BarView.swift) shows the session as `AgentActivity` and is
// where irreversible actions are confirmed (`ConfirmGate`). `HUDModel` owns it and drives it from
// the live session's events. The app runs as an accessory (no Dock icon): its controls live in a
// menu bar item (MenuBar.swift), the log in the "활동 로그" window (ActivityLogView.swift) and the
// defaults keys in the Settings window (SettingsView.swift).
//
// Launch arguments (for testing the bundled app with `open -a ... --args ...`):
//   --task TEXT        run this task right away
//   --voice-file PATH  transcribe this audio file and run it as the task
//   --quit-when-done   quit after that task finishes
// A task from launch arguments only runs after the user confirms it in an alert.
// Everything shown in the log is also appended to ~/Library/Logs/OpenSkydive.log.
#if os(macOS)
import AppKit
import Carbon.HIToolbox
import SwiftUI
import SkydiveKit
import SkydiveMac

@MainActor
final class HUDModel: ObservableObject {
    /// The last 500 log lines (the log file keeps everything).
    @Published private(set) var log: [String] = []
    /// Lines dropped from the front of `log` so far, so a line's id (`logDropped` + index) never
    /// changes and the activity log can scroll to the newest one.
    private(set) var logDropped = 0
    /// The core's live state: idle · acting · paused.
    @Published var liveState = "idle"
    @Published var listening = false
    @Published var heard = ""
    /// One line for the log file: permissions, LLM endpoint, key source, tunnel, screen, speech.
    @Published var status = ""
    /// The same status split for the menu: Accessibility, Screen Recording, LLM, tunnel.
    @Published private(set) var statusLines: [String] = []
    @Published var screenWatching = false
    /// The user asked for the activity log window in this run (`ActivityLogView` closes a window
    /// SwiftUI opened on its own at launch).
    var logWindowWanted = false

    // Floating bar
    /// What the bar shows. Every change re-places the bar and (re)arms the fade back to idle.
    @Published var activity = AgentActivity() {
        didSet { if activity != oldValue { activityChanged() } }
    }
    /// Microphone level while listening, 0…1, smoothed.
    @Published var level: Float = 0
    /// The bar's expanded panel (step list and text field) is open.
    @Published var expanded = false {
        didSet { if expanded != oldValue { updateBar() } }
    }
    /// The user hid the bar (menu "바 숨기기"). ⌥Space shows it again; a confirm request shows the
    /// bar while it is open but leaves this choice alone.
    @Published var barHidden = false {
        didSet {
            guard barHidden != oldValue else { return }
            if barHidden, expanded {
                bar?.endEditing()
                expanded = false
            }
            updateBar()
        }
    }
    /// Text in the expanded bar's field.
    @Published var typed = ""

    var acting: Bool { liveState == "acting" }

    private var bridge: AgentBridge?
    private var live: LiveSession?
    /// One desktop for the app's lifetime, so element ids stay stable across agent restarts too.
    /// The app trusts only its own defaults, not its environment (see `AgentLocator`). The
    /// Settings window marks a field as overridden only for a variable set here.
    static let appEnvironment: [String: String] = [:]
    private let desktop = AXDesktop(screenshots: AppDefaults.store.bool(forKey: "SendScreenshot"),
                                    pointerMode: AppDefaults.store.bool(forKey: "UseSystemCursor") ? .system : .virtual)
    /// Where the agent clicks and scrolls, drawn apart from the user's own pointer.
    private let agentCursor = AgentCursor()
    private var watcher: ScreenWatcher?
    private var inputMonitor: InputMonitor?
    private var bar: FloatingBarController?
    /// Holds the agent's confirm handler until the user answers in the bar or the prompt is withdrawn.
    private let gate = ConfirmGate()
    /// The id of the confirm request the pump just reported, for its handler (which gets no id).
    private let confirmIds = PendingConfirmId()
    /// The prompt the bar shows (set when it went up), for the safety net in `activityChanged`.
    private var shownConfirmId: String?
    /// Bumped by every arming sequence, so only the latest one marks the prompt shown.
    private var armGeneration = 0
    /// The pending fade from done / paused / error back to idle.
    private var expiry: Task<Void, Never>?
    private var expiryPhase: BarPhase = .idle
    private var expiryLine = ""
    /// The target app's focused window (global Quartz coordinates), read off the main actor.
    private var targetWindowFrame: CGRect?
    private var targetFrameRequest = 0
    /// The bar settings `updateBar` last applied, so a defaults change re-places the bar only when
    /// one of them changed.
    private var appliedPlacement: BarPlacement?
    private var appliedShowWhenIdle: Bool?
    private var launched = false
    /// The agent settings the running agent was started with (`LocalSettings.agentFingerprint`).
    private var agentFingerprint: String?
    /// Speech end of the current command, for the "end of speech -> first action" measurement.
    private var runSpeechEnd: Date?
    private var firstActionSeen = true
    /// Whether this utterance's `final:false` warm-up was already sent (once per utterance).
    private var partialSent = false
    private let voice = VoiceInput()
    private var voiceReady = false
    /// The app the user was working in before the HUD came to the front; tasks act on it.
    /// The bar follows it to another screen only while a command runs (and once when a command
    /// starts, in `run`): following every app switch made the bar jump between monitors while idle.
    private var targetApp: NSRunningApplication? {
        didSet { if targetApp != oldValue, acting { refreshTargetScreen() } }
    }
    private var speechEnd: Date?
    private var quitWhenDone = false
    private static let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/OpenSkydive.log")

    init() {
        let me = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != me {
            targetApp = front
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != me else { return }
            MainActor.assumeIsolated { self?.targetApp = app }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdownAgent() }
        }
        // The Settings window writes the defaults: the bar settings apply at once.
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.defaultsChanged() }
        }
        // The menu bar item's menu is opening: show current permissions and tunnel state. Only
        // that menu (recognized by its own item), not the bar field's or a picker's.
        NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu, MenuBarContent.isStatusMenu(menu) else { return }
                self?.refreshStatus()
            }
        }
    }

    /// Adds a line to the log window and the log file, redacted once here for both.
    func append(_ raw: String) {
        let line = Self.redactTyped(raw)
        log.append(line)
        if log.count > 500 {
            logDropped += log.count - 500
            log.removeFirst(log.count - 500)
        }
        Self.writeLog(line)
    }

    /// Clears the log shown in the activity log window (the log file keeps it).
    private func clearLog() {
        logDropped += log.count
        log.removeAll()
    }

    nonisolated func post(_ line: String) {
        Task { @MainActor in self.append(line) }
    }

    /// The log file keeps timings and outcomes, not what was typed: text the agent types can be a
    /// password or a private message (`append` redacts the line first). Owner-only, rotated at
    /// 5 MB (one previous file kept).
    private static func writeLog(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = Data("\(stamp) \(line)\n".utf8)
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: logURL.path))?[.size] as? Int, size > 5_000_000 {
            let old = logURL.appendingPathExtension("1")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: logURL, to: old)
        }
        if !fm.fileExists(atPath: logURL.path) {
            fm.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logURL.path)
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        }
    }

    /// How an action appears in the log: typed text only as its length (it can be a password).
    nonisolated static func loggable(_ action: Action) -> String {
        if case .typeText(let t) = action.kind { return "type (\(t.count) chars)" }
        return action.compactDescription
    }

    /// Backstop for any other line that quotes typed text: `type "secret"` -> `type (6 chars)`. Greedy to the line's last quote: typed text is not
    /// escaped in log lines, so a quote inside it must not end the match early.
    static func redactTyped(_ line: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"type "(.*)""#, options: .dotMatchesLineSeparators)
        else { return line }
        var out = line
        for m in re.matches(in: line, range: NSRange(line.startIndex..., in: line)).reversed() {
            guard let whole = Range(m.range, in: line), let body = Range(m.range(at: 1), in: line) else { continue }
            out.replaceSubrange(whole, with: "type (\(line[body].count) chars)")
        }
        return out
    }

    // MARK: Startup

    /// Creates the floating bar (once), bound to this model.
    func prepareBar() {
        guard bar == nil else { return }
        let bar = FloatingBarController(rootView: BarRoot(model: self))
        bar.onLostKey = { [weak self] in self?.barLostKey() }
        bar.onFrameChange = { [weak self] in self?.barFrameChanged() }
        self.bar = bar
        refreshTargetScreen()
        updateBar()
    }

    /// Opens the tunnel and starts the agent (which prefills the system prompt) shortly after
    /// launch, so the first command skips the SSH handshake, the agent start and the prefill.
    /// Quietly: a problem is reported when a command needs it.
    private func prewarmSoon() {
        guard !CommandLine.arguments.contains("--task"), !CommandLine.arguments.contains("--voice-file") else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard self.live == nil, AXDesktop.isTrusted() else { return }
            guard let live = self.prepareLive(reportToBar: false) else { return }
            // The agent picks its mode from the first message: an idle core ignores user
            // activity, so this only starts live mode now (and its system prompt prefill).
            try? live.userActivity("launch")
            self.append("prewarm: tunnel and agent ready")
        }
    }

    func onLaunch() {
        guard !launched else { return }
        launched = true
        append("open-skydive \(Bundle.main.bundleIdentifier ?? "(no bundle)") — live mode")
        prepareBar()
        refreshStatus(promptAX: true)
        append(status)
        if !AXDesktop.isTrusted() { activity.fail(Self.accessibilityMissing, fix: .accessibility) }
        startInputMonitor()
        desktop.onPointer = { [weak self] event in
            Task { @MainActor in self?.agentCursor.show(event) }
        }
        append("pointer: \(desktop.pointerMode == .virtual ? "agent cursor (your mouse stays yours)" : "system cursor")")
        Task { await startScreenWatching() }
        prewarmSoon()
        let args = CommandLine.arguments
        func arg(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        quitWhenDone = args.contains("--quit-when-done")
        if let path = arg("--voice-file") {
            Task { await self.runVoiceFile(path) }
        } else if let t = arg("--task") {
            if confirmLaunchTask(t) {
                run(t)
            } else {
                showWaitingTask(t)
            }
        }
    }

    func refreshStatus(promptAX: Bool = false) {
        let ax = AXDesktop.isTrusted(prompt: promptAX)
        // Existence only: the status never reads (decrypts) the key.
        let key = LLMConfig.apiKeySource(environment: Self.appEnvironment) ?? "missing"
        let baseURL = LocalSettings.value(env: "SKYDIVE_LLM_BASE_URL", key: "LLMBaseURL", environment: Self.appEnvironment)
        let endpoint = URL(string: baseURL ?? "http://127.0.0.1:30590/v1").map { "\($0.host ?? "?"):\($0.port.map(String.init) ?? "")" } ?? "?"
        let tunnel = LLMTunnel.configured(environment: Self.appEnvironment).map { LLMTunnel.isNeeded(environment: Self.appEnvironment) ? (LLMTunnel.isUp(port: $0.localPort) ? "up" : "down") : "n/a" } ?? "n/a"
        let screen = screenWatching ? "watching" : (ScreenWatcher.hasPermission ? "off" : "not allowed?")
        status = "Accessibility: \(ax ? "ok" : "NOT allowed")  ·  LLM: \(endpoint)  ·  API key: \(key)  ·  tunnel: \(tunnel)  ·  screen: \(screen)  ·  speech: \(voice.supportsOnDevice ? "on-device" : "server") ko-KR"
        let lines = ["Accessibility: \(ax ? "ok" : "NOT allowed")",
                     "Screen Recording: \(screen)",
                     "LLM: \(endpoint)  ·  API key: \(key)",
                     "Tunnel: \(tunnel)"]
        if lines != statusLines { statusLines = lines }
    }

    // MARK: Perception

    /// Starts the screen watcher if Screen Recording is already allowed. Never prompts: the
    /// system dialog only comes from the explicit "Enable screen watching" button.
    func startScreenWatching(probe: Bool = false) async {
        guard !screenWatching, probe || ScreenWatcher.hasPermission else { refreshStatus(); return }
        let w = watcher ?? ScreenWatcher()
        watcher = w
        if await w.start(probe: probe) {
            desktop.watcher = w
            screenWatching = true
            append("screen watching on (\(w.fps) fps, changed regions + settle)")
        } else if probe {
            append("Screen Recording is not allowed yet (\(w.error ?? "capture failed")): System Settings > Privacy & Security > Screen Recording, enable Open Skydive, then press this button again")
            activity.fail("화면 기록 권한이 필요해요", fix: .screenRecording)
        } else {
            append("screen watching failed: \(w.error ?? "unknown error")")
        }
        refreshStatus()
    }

    /// The "Enable screen watching" button: asks for Screen Recording if the preflight says it is
    /// missing, then tries to capture anyway (the preflight can be stale on recent macOS).
    func enableScreenWatching() {
        if !ScreenWatcher.hasPermission { ScreenWatcher.requestPermission() }
        Task { await startScreenWatching(probe: true) }
    }

    /// Real mouse/keyboard use in other apps while the agent acts takes control back.
    private func startInputMonitor() {
        let monitor = InputMonitor { [weak self] kind in
            MainActor.assumeIsolated { self?.userTookOver(kind) }
        }
        monitor.start()
        inputMonitor = monitor
    }

    private func userTookOver(_ kind: String) {
        // The session's state is updated by the pump the moment the core reports it; the
        // published `liveState` follows a main-queue hop later.
        guard let live, live.state == "acting", !live.userHasControl else { return }
        // The session withdraws its own pending confirm; the gate is closed too in case its
        // prompt opened after that.
        defer { gate.withdraw() }
        do {
            try live.userActivity(kind)
            append("user took over (\(kind)) — pausing the agent")
        } catch {
            append("user_activity failed: \(error)")
        }
    }

    // MARK: Voice

    private func ensureVoice() async -> Bool {
        if voiceReady { return true }
        do {
            try await VoiceInput.requestAuthorization()
            voiceReady = true
            return true
        } catch {
            append("voice: \(error)")
            return false
        }
    }

    /// ⌥Space, the mic button, or a click on the idle / listening bar. Shows the bar if hidden.
    /// Does nothing while a confirm is open: only its two buttons react then.
    func toggleListening() {
        guard activity.phase != .confirm else { return }
        if listening { voice.stop(); return }
        barHidden = false
        Task {
            let ready = await ensureVoice()
            // A confirm may have opened while authorization was checked.
            guard activity.phase != .confirm else { return }
            guard ready else {
                activity.fail("마이크나 음성 인식을 쓸 수 없어요")
                return
            }
            heard = ""
            partialSent = false
            voice.silenceTimeout = Self.silenceTimeout
            do {
                try voice.listen(onPartial: { text in
                    Task { @MainActor in self.heardPartial(text) }
                }, onLevel: { @Sendable value in
                    // The audio render thread: hop to main before touching the model.
                    Task { @MainActor in self.levelHeard(value) }
                }, onFinal: { result in
                    Task { @MainActor in self.voiceFinished(result) }
                })
                listening = true
                level = 0
                activity.startListening()
                NSSound(named: "Tink")?.play()
                append(acting ? "listening (a new command re-plans the current one)..." : "listening...")
            } catch {
                append("voice: \(error)")
                activity.fail("마이크나 음성 인식을 쓸 수 없어요")
            }
        }
    }

    /// Smoothed, so the orb breathes instead of flickering with every buffer.
    private func levelHeard(_ value: Float) {
        guard listening else { return }
        level = level * 0.6 + min(max(value, 0), 1) * 0.4
    }

    /// First words of an utterance: let the core start observing and prefilling now.
    private func heardPartial(_ text: String) {
        heard = text
        activity.heard(text)
        guard !partialSent else { return }
        partialSent = true
        // Not reported on the bar: it still shows the transcript, and the final utterance
        // reports the same failure.
        guard let live = prepareLive(reportToBar: false) else { return }
        do {
            try live.say(text, final: false)
            append("speech started: warm-up sent")
        } catch {
            append("utterance failed: \(error)")
        }
    }

    private func voiceFinished(_ result: Result<String, Error>) {
        listening = false
        level = 0
        activity.stopListening()
        switch result {
        case .failure(let e):
            append("voice: \(e)")
        case .success(let text):
            let end = voice.lastSpeechAt ?? Date()
            append("heard: \(text)  (final \(Int(Date().timeIntervalSince(end) * 1000)) ms after last word)")
            handleSpoken(text, speechEnd: end)
        }
    }

    private func handleSpoken(_ text: String, speechEnd: Date) {
        heard = text
        self.speechEnd = speechEnd
        run(text)
    }

    func runVoiceFile(_ path: String) async {
        do {
            try await VoiceInput.requestSpeechAuthorization()
            let t0 = Date()
            let text = try await voice.transcribe(file: URL(fileURLWithPath: path))
            append("heard (file): \(text)  (\(Int(Date().timeIntervalSince(t0) * 1000)) ms to transcribe)")
            guard confirmLaunchTask(text) else {
                showWaitingTask(text)
                return
            }
            handleSpoken(text, speechEnd: Date())
        } catch {
            append("voice file: \(error)")
            if quitWhenDone { NSApp.terminate(nil) }
        }
    }

    /// A launch task the user did not confirm: put it in the bar's field and open the expanded
    /// panel so it is visible (even if the bar was hidden), without focusing the field or making
    /// the panel key. The user can send it with Return after clicking the field.
    private func showWaitingTask(_ text: String) {
        typed = text
        barHidden = false
        expanded = true
        append("launch task not confirmed; it waits in the bar's text field")
    }

    /// Tasks that arrive through launch arguments could come from any local process; since this
    /// app holds Accessibility permission, a person must confirm them before anything runs.
    private func confirmLaunchTask(_ text: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Run this task?"
        alert.informativeText = "Open Skydive was launched with a task:\n\n\(text)"
        alert.addButton(withTitle: "Run")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: Run

    /// Sends a command (spoken, typed in the bar, or from launch arguments) as a final utterance.
    /// While the agent acts this is the correction: the core cancels its stream and re-plans with
    /// the new words. Returns whether it was sent.
    @discardableResult
    func run(_ command: String) -> Bool {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        guard let live = prepareLive() else { finishIfAsked(); return false }

        // Act on the app the user was in, not on this HUD.
        let me = ProcessInfo.processInfo.processIdentifier
        if let app = targetApp, !app.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == me {
            app.activate()
            append("target app: \(app.localizedName ?? "?")")
        }
        refreshTargetScreen()

        runSpeechEnd = speechEnd
        speechEnd = nil
        firstActionSeen = false
        append("say: \(text)")
        activity.commandSent(text, at: Date())
        // A new final utterance withdraws any prompt still open (the session withdraws its own
        // pending confirm in `say`; this also closes a prompt that opened after that).
        defer { gate.withdraw() }
        do {
            try live.say(text, final: true)
            return true
        } catch {
            append("utterance failed: \(error)")
            activity.fail("명령을 보내지 못했어요")
            dropAgent()
            return false
        }
    }

    /// Seconds of silence that end an utterance (Settings; 0.7 by default, 0.4–2).
    static var silenceTimeout: TimeInterval {
        let v = AppDefaults.store.object(forKey: "SilenceTimeout") as? Double ?? VoiceInput.defaultSilenceTimeout
        return min(2, max(0.4, v))
    }

    private static let accessibilityMissing = "손쉬운 사용 권한이 필요해요"

    /// Checks permissions and the tunnel, then returns the live session, starting the agent if
    /// it is not running. Nil (with the reason logged, and shown on the bar if `reportToBar`) if
    /// something is missing.
    private func prepareLive(reportToBar: Bool = true) -> LiveSession? {
        func fail(_ message: String, fix: FixLink? = nil) -> LiveSession? {
            if reportToBar { activity.fail(message, fix: fix) }
            return nil
        }
        if let live, let bridge, bridge.isRunning, live.isRunning {
            // The agent outlives the SSH tunnel (an idle link can drop): re-check it on every
            // command, or each one fails with "connection refused" until the app restarts.
            if LLMTunnel.isNeeded(environment: Self.appEnvironment),
               let port = LLMTunnel.configured(environment: Self.appEnvironment)?.localPort,
               !LLMTunnel.isUp(port: port) {
                let tunnel = LLMTunnel.ensure(environment: Self.appEnvironment)
                append(tunnel.message)
                refreshStatus()
                guard tunnel.ok else { return fail("LLM 터널을 열지 못했어요") }
            }
            return live
        }
        guard AXDesktop.isTrusted(prompt: true) else {
            append(AXDesktop.permissionHelp)
            return fail(Self.accessibilityMissing, fix: .accessibility)
        }
        guard let agent = AgentLocator.find() else {
            append(AgentLocator.runningInAppBundle ? "skydive-agent is missing from the app bundle: rebuild with scripts/build-app.sh" : "skydive-agent not found: set SKYDIVE_AGENT_PATH or build core/")
            return fail("에이전트를 찾을 수 없어요")
        }
        let tunnel = LLMTunnel.ensure(environment: Self.appEnvironment)
        append(tunnel.message)
        refreshStatus()
        guard tunnel.ok else { return fail("LLM 터널을 열지 못했어요") }
        guard let live = startAgent(agent) else { return fail("에이전트를 시작하지 못했어요") }
        return live
    }

    /// The long-lived agent + live session. Keeping it alive is what gives the core its timeline.
    private func startAgent(_ agent: URL) -> LiveSession? {
        dropAgent()
        // What "새 대화" compares against to decide whether the agent must restart.
        agentFingerprint = LocalSettings.agentFingerprint(environment: Self.appEnvironment)
        var config = LLMConfig.resolve(environment: Self.appEnvironment)
        // Images reach the model only with this on: crops of changed regions (Send screenshots)
        // and the window image for apps whose UI tree is too sparse (Vision, on by default).
        let vision = AppDefaults.store.object(forKey: "Vision") as? Bool ?? true
        desktop.vision = vision
        if vision || AppDefaults.store.bool(forKey: "SendScreenshot") { config.sendScreenshot = true }
        config.prewarm = true
        let keySource = config.apiKeySource ?? "none"
        let bridge = AgentBridge(executableURL: agent,
                                 environment: config.childEnvironment(),
                                 onStderr: { [weak self] in self?.post("agent| \($0)") })
        let gate = self.gate
        let desktop = self.desktop
        let confirmIds = self.confirmIds
        let confirm: LiveSession.ConfirmHandler = { [weak self] action, reason in
            // The pump reports the request, with its id, right before it calls this handler.
            guard let id = confirmIds.take() else { return false }
            // Off the main actor: reading the role is an AX call into the target app.
            let labels = Self.labels(for: action, desktop: desktop)
            let detail = AgentActivity.confirmDetail(for: action, role: Self.role(for: action, desktop: desktop))
            let model = self
            // Withdrawn while the labels were read: never open (opening would resolve any other
            // prompt that is open).
            guard !Task.isCancelled else { return false }
            // The session cancels this task when it withdraws the request; the gate ignores task
            // cancellation, so close this prompt (and only this one) here, including when it was
            // withdrawn just before it opened.
            let approved = await withTaskCancellationHandler {
                await gate.ask(id: id) {
                    if Task.isCancelled { gate.withdraw(id: id); return }
                    Task { @MainActor in
                        model?.confirmOpened(id: id, action: action, reason: reason, detail: detail, labels: labels)
                    }
                }
            } onCancel: {
                gate.withdraw(id: id)
            }
            await MainActor.run { model?.confirmResolved(id: id) }
            return approved
        }
        let live = LiveSession(transport: bridge, desktop: desktop, confirm: confirm) { [weak self] ev in
            self?.handle(ev, keySource: keySource)
        }
        do {
            try bridge.start()
        } catch {
            append("\(error)")
            return nil
        }
        live.start()
        append("agent started (pid \(bridge.processIdentifier)) — new conversation")
        self.bridge = bridge
        self.live = live
        return live
    }

    /// Element labels an event or confirm request needs (the click target's), keyed by id, as the
    /// latest observation gave them. A lookup in `AXDesktop`: no AX call on the agent's path.
    nonisolated private static func labels(for action: Action, desktop: AXDesktop) -> [String: String] {
        guard case .click(let target) = action.kind, let label = desktop.label(forId: target) else { return [:] }
        return [target: label]
    }

    /// The click target's AX role, for the confirm prompt's canonical detail. Off the main actor.
    nonisolated private static func role(for action: Action, desktop: AXDesktop) -> String? {
        guard case .click(let target) = action.kind else { return nil }
        return desktop.role(forId: target)
    }

    nonisolated private static func labels(for ev: LiveEvent, desktop: AXDesktop) -> [String: String] {
        guard case .actionExecuted(_, _, let action, _, _, _) = ev else { return [:] }
        return labels(for: action, desktop: desktop)
    }

    /// Renders live-session events. Called on the session's pump task, so it hops to main.
    nonisolated private func handle(_ ev: LiveEvent, keySource: String) {
        switch ev {
        case .confirmRequested(let id, _, _):
            // Synchronously before the session calls the confirm handler, which takes it.
            confirmIds.set(id)
        case .confirmWithdrawn(let id):
            gate.withdraw(id: id)
        case .agentExited:
            gate.withdraw()
        default:
            break
        }
        let labels = Self.labels(for: ev, desktop: desktop)
        let at = Date()
        Task { @MainActor in
            self.activity.apply(ev, at: at, label: { labels[$0] })
            if case .confirmWithdrawn = ev { self.resumeListeningFace() }
        }

        switch ev {
        case .state(let s):
            Task { @MainActor in
                guard s != self.liveState else { return }
                self.liveState = s
                self.append("state: \(s)")
            }
        case .observed(let seq, let app, let n, let regions, let settled, let at, _):
            var line = "[\(at) ms] observe #\(seq) \(app) (\(n) elements)"
            if let settled { line += ", settled_ms \(settled)" }
            if let regions { line += ", \(regions) changed region\(regions == 1 ? "" : "s")" }
            post(line)
        case .actionExecuted(_, let step, let action, let outcome, let at, _):
            let now = Date()
            let line = "[\(at) ms] step \(step): \(Self.loggable(action)) \(outcome.ok ? "ok" : "FAIL \(outcome.error ?? "")")"
            Task { @MainActor in
                if !self.firstActionSeen {
                    self.firstActionSeen = true
                    if let end = self.runSpeechEnd {
                        self.append("end of speech -> first action: \(Int(now.timeIntervalSince(end) * 1000)) ms")
                    }
                }
                self.append(line)
            }
        case .confirmWithdrawn(let id):
            post("confirm \(id) withdrawn (the agent no longer waits for it)")
        case .actionDropped(_, let step, let action, let reason):
            post("step \(step): \(Self.loggable(action)) DROPPED (\(reason))")
        case .metrics(let m):
            post("  ttft \(m.ttftMs) ms, first action \(m.firstActionMs.map(String.init) ?? "-") ms, total \(m.totalMs) ms")
        case .log(let level, let message) where level != "debug":
            post("  \(message)")
        case .ready(let model, _):
            post("ready (\(model), key: \(keySource))")
        case .finished(let summary, let steps, let ok):
            Task { @MainActor in
                self.append("finished ok=\(ok): \(summary) (\(steps) steps)")
                self.finishIfAsked()
            }
        case .error(let message):
            post("error: \(message)")
        case .agentExited:
            Task { @MainActor in
                self.append("agent exited (the next command starts a new one)")
                self.dropAgent()
                self.finishIfAsked()
            }
        default:
            break
        }
    }

    /// Forgets the agent without waiting (used when it died or before replacing it).
    private func dropAgent() {
        live?.stop()
        gate.withdraw()
        bridge?.terminate()
        bridge = nil
        live = nil
        liveState = "idle"
    }

    /// Clean shutdown, e.g. on app quit.
    func shutdownAgent() {
        live?.stop()
        gate.withdraw()
        bridge?.shutdown(timeout: 1)
        bridge = nil
        live = nil
        inputMonitor?.stop()
        watcher?.stop()
    }

    /// Makes the core forget the timeline; the next command starts fresh. If the agent settings
    /// changed since the agent started, the agent is dropped instead, so the next command starts
    /// a new one with the new settings.
    func newConversation() {
        guard !acting else { return }
        gate.withdraw()
        var restarted = false
        if let live, let bridge, bridge.isRunning {
            if LocalSettings.agentFingerprint(environment: Self.appEnvironment) != agentFingerprint {
                dropAgent()
                restarted = true
            } else {
                do { try live.reset() } catch { append("reset failed: \(error)"); return }
            }
        }
        clearLog()
        heard = ""
        typed = ""
        activity = AgentActivity()
        append("— new conversation —")
        if restarted { append("settings changed: the next command starts a new agent") }
    }

    private func finishIfAsked() {
        guard quitWhenDone else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }

    /// Stop = pause the agent (`user_activity` "stop"). The agent and its context stay alive, so
    /// the next command can refer to what happened before.
    func stop() {
        defer { gate.withdraw() }
        guard let live else { return }
        do {
            try live.userActivity("stop")
            append("stopped (agent paused; context kept)")
        } catch {
            append("stop failed: \(error)")
            dropAgent()
        }
    }

    // MARK: Floating bar

    /// A click on the bar, per the spec's table. Also fires for a click on the expanded panel's
    /// step list, which collapses it.
    func tapBar() {
        // By the face on screen: listening and confirm show over an expanded panel.
        if BarFace(phase: activity.phase, expanded: expanded) == .expanded { expanded = false; return }
        switch activity.phase {
        case .idle: if !listening { toggleListening() }
        case .listening: if listening { voice.stop() }  // stops and sends what was heard
        case .acting, .done, .paused, .error: expanded = true
        case .confirm: break  // only its two buttons react
        }
    }

    /// The idle bar's keyboard button: the expanded panel with the field focused. The panel is
    /// made key now so the field's focus request lands.
    func openKeyboard() {
        expanded = true
        bar?.beginEditing()
    }

    /// The expanded field gained or lost focus. Typing while the agent acts takes control back,
    /// like typing in another app: the agent pauses before the panel takes the keyboard.
    func fieldFocusChanged(_ focused: Bool) {
        if focused {
            userTookOver("keyboard")
            bar?.beginEditing()
        } else {
            bar?.endEditing()
        }
    }

    /// Return in the expanded field: the panel gives the keyboard back to the target app, then
    /// the text goes out as a final utterance (a correction while acting).
    func submitTyped() {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        bar?.endEditing()
        expanded = false
        if let app = targetApp, !app.isTerminated { app.activate() }
        if run(text) { typed = "" }
    }

    /// Allow / Deny in the bar. Allow is ignored during the gate's arming delay.
    func answerConfirm(_ approved: Bool) {
        guard let id = activity.confirm?.id, gate.answer(id: id, approved) else { return }
        append("confirm \(id): \(approved ? "allowed" : "denied") in the bar")
        activity.confirmEnded()
        resumeListeningFace()
    }

    func openFix(_ link: FixLink) {
        let pane = link == .accessibility ? "Privacy_Accessibility" : "Privacy_ScreenCapture"
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// The gate opened a prompt: show it on the bar with a sound and a haptic tap. A hidden bar
    /// shows for the prompt (`updateBar`) and hides again after it; `barHidden` is left alone.
    private func confirmOpened(id: String, action: Action, reason: String, detail: String,
                               labels: [String: String]) {
        guard gate.openId == id else { return }  // withdrawn while this hop was queued
        activity.confirmRequested(id: id, action: action, reason: reason, detail: detail, label: { labels[$0] })
        shownConfirmId = id
        NSSound(named: "Funk")?.play()
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        append("confirm \(id): \(Self.loggable(action)) — asking in the bar (\(reason))")
        // Allow arms only once the prompt is on screen and still (`ConfirmGate.markShown`).
        armConfirm(id: id)
    }

    /// The panel got a new frame. With a prompt up, Allow is disarmed until the move settles.
    private func barFrameChanged() {
        guard let id = shownConfirmId, activity.phase == .confirm else { return }
        gate.markMoved(id: id)
        armConfirm(id: id)
    }

    /// Waits for the panel to stop moving, then starts the gate's arming clock for `id`. A later
    /// call supersedes an earlier one.
    private func armConfirm(id: String) {
        armGeneration += 1
        let generation = armGeneration
        let start = Date()
        bar?.afterFrameSettles { [weak self] in
            self?.markConfirmShown(id: id, since: start, generation: generation)
        }
    }

    /// The panel's frame stopped moving with the prompt up. Also waits out the face's own morph
    /// (the 0.35 s bar spring, or the 0.2 s crossfade with Reduce Motion) since the prompt opened
    /// or moved, then starts the gate's arming clock.
    private func markConfirmShown(id: String, since start: Date, generation: Int) {
        let morph: TimeInterval = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.2 : 0.35
        let remaining = morph - Date().timeIntervalSince(start)
        Task { @MainActor [weak self] in
            if remaining > 0 { try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
            guard let self, generation == armGeneration, shownConfirmId == id, activity.phase == .confirm,
                  let bar, bar.isVisible else { return }
            // The content resized again meanwhile: wait for that move to finish too.
            guard bar.isFrameSettled else {
                bar.afterFrameSettles { [weak self] in
                    self?.markConfirmShown(id: id, since: start, generation: generation)
                }
                return
            }
            gate.markShown(id: id)
        }
    }

    /// The prompt resolved (answered, withdrawn or replaced). Leaves the bar alone if it already
    /// moved on (a new command, an error, a new conversation).
    private func confirmResolved(id: String) {
        guard activity.phase == .confirm, activity.confirm?.id == id else { return }
        activity.confirmEnded()
        resumeListeningFace()
    }

    /// A confirm that opened while the mic was on has ended: show listening again rather than
    /// acting with the mic still running.
    private func resumeListeningFace() {
        guard listening, activity.phase == .acting else { return }
        activity.startListening()
        activity.heard(heard)
    }

    /// The panel lost key while the user was editing: they clicked elsewhere, which collapses it.
    private func barLostKey() {
        bar?.endEditing()
        expanded = false
    }

    private func activityChanged() {
        // Safety net: a prompt that left the bar without an answer (an error, a reset, a pause
        // replaced it) must not keep the agent waiting with no Allow/Deny on screen.
        if let shown = shownConfirmId, activity.phase != .confirm || activity.confirm?.id != shown {
            shownConfirmId = nil
            gate.withdraw(id: shown)
        }
        scheduleExpiry()
        updateBar()
    }

    /// Done fades back to idle after 4 s, paused and error after 3 s. Entering any other phase (a
    /// new command, listening) cancels the pending fade.
    private func scheduleExpiry() {
        let phase = activity.phase
        defer { expiryPhase = phase; expiryLine = activity.line }
        guard phase != expiryPhase || (phase == .error && activity.line != expiryLine) else { return }
        expiry?.cancel()
        expiry = nil
        let seconds: UInt64
        switch phase {
        case .done: seconds = 4
        case .paused, .error: seconds = 3
        default: return
        }
        expiry = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.activity.expire()
        }
    }

    /// The edge the user chose for the bar (`BarPlacement` default, "bottom" or "top").
    private var storedPlacement: BarPlacement {
        AppDefaults.store.string(forKey: "BarPlacement").flatMap(BarPlacement.init(rawValue:)) ?? .bottom
    }

    private var storedShowWhenIdle: Bool {
        AppDefaults.store.object(forKey: "BarShowWhenIdle") as? Bool ?? true
    }

    /// A default changed through this process (the Settings window). Re-places or hides the bar
    /// right away if its placement or idle visibility changed; the other keys apply later.
    /// `defaults write` from another process posts no notification, so it applies only at the
    /// next `updateBar()`.
    private func defaultsChanged() {
        guard bar != nil, storedPlacement != appliedPlacement || storedShowWhenIdle != appliedShowWhenIdle
        else { return }
        updateBar()
    }

    /// Places the bar for the current activity and shows or hides it.
    private func updateBar() {
        guard let bar else { return }
        let showWhenIdle = storedShowWhenIdle
        appliedPlacement = storedPlacement
        appliedShowWhenIdle = showWhenIdle
        let wanted: Bool
        switch activity.phase {
        case .confirm, .listening: wanted = true
        case .idle: wanted = !barHidden && (showWhenIdle || expanded)
        case .acting, .done, .paused, .error: wanted = !barHidden
        }
        bar.relayout(placement: BarLayout.placement(preferred: storedPlacement, coveredByBar: activity.coveredByBar),
                     screen: targetScreen())
        if wanted {
            if !bar.isVisible { bar.show() }
            bar.contentSizeChanged()
        } else if bar.isVisible {
            bar.hide()
        }
    }

    /// The screen of the target app's focused window, from the last frame read; nil keeps the
    /// bar's current screen.
    private func targetScreen() -> NSScreen? {
        targetWindowFrame.flatMap { FloatingBarController.screen(forQuartzWindowFrame: $0) }
    }

    /// Reads the target app's focused window frame off the main actor (a synchronous AX call into
    /// an app that may hang), then re-places the bar. Called when the target app changes and once
    /// per command.
    private func refreshTargetScreen() {
        guard let pid = targetApp?.processIdentifier else { return }
        targetFrameRequest += 1
        let request = targetFrameRequest
        Task.detached(priority: .userInitiated) { [weak self] in
            let frame = AXDesktop.focusedWindowFrame(pid: pid)
            await MainActor.run { [self] in
                guard let self, request == self.targetFrameRequest else { return }
                self.targetWindowFrame = frame
                self.updateBar()
            }
        }
    }
}

/// Hands a confirm request's id from the session's event callback to its confirm handler.
private final class PendingConfirmId: @unchecked Sendable {
    private let lock = NSLock()
    private var id: String?

    func set(_ id: String) { lock.withLock { self.id = id } }

    func take() -> String? {
        lock.withLock {
            defer { id = nil }
            return id
        }
    }
}

// MARK: - Global hotkey (⌥Space), Carbon: needs no extra permission

final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private static var action: (() -> Void)?

    init(keyCode: UInt32 = UInt32(kVK_Space), modifiers: UInt32 = UInt32(optionKey), action: @escaping () -> Void) {
        HotKey.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { HotKey.action?() }
            return noErr
        }, 1, &spec, nil, &handler)
        let id = EventHotKeyID(signature: OSType(0x534B5944), id: 1) // 'SKYD'
        RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}


// MARK: - View

/// The floating bar's content, bound to the model.
struct BarRoot: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        BarView(activity: model.activity, level: model.level, acting: model.acting,
                expanded: $model.expanded, typed: $model.typed,
                onTapBar: { model.tapBar() },
                onKeyboard: { model.openKeyboard() },
                onStop: { model.stop() },
                onConfirm: { model.answerConfirm($0) },
                onSubmit: { model.submitTyped() },
                onFieldFocus: { model.fieldFocusChanged($0) },
                onNewConversation: { model.newConversation() },
                onFix: { model.openFix($0) })
    }
}

/// Launch: an accessory app (no Dock icon) whose surfaces are the floating bar and the menu bar
/// item. Owns the one `HUDModel` the scenes share.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = HUDModel()
    private var hotKey: HotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.prepareBar()
        let model = self.model
        if hotKey == nil {
            hotKey = HotKey { MainActor.assumeIsolated { model.toggleListening() } }
        }
        model.onLaunch()
    }

    /// Closing the activity log or Settings leaves the bar and the menu bar item running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct SkydiveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Open Skydive", systemImage: "sparkles") {
            MenuBarContent(model: delegate.model)
        }
        .menuBarExtraStyle(.menu)
        Window("활동 로그", id: ActivityLogView.windowId) {
            ActivityLogView(model: delegate.model)
        }
        Settings {
            SettingsView()
        }
    }
}
#else
@main
enum SkydiveAppUnsupported {
    static func main() {
        print("SkydiveApp is macOS-only. Use `swift run skydive --sim --task ...` on this platform.")
    }
}
#endif
