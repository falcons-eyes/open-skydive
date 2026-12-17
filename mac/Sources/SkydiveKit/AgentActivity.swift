import Foundation

/// What the floating bar is showing.
public enum BarPhase: Equatable, Sendable { case idle, listening, acting, confirm, done(ok: Bool), paused, error }

/// One executed step of the current command, as listed in the bar.
public struct ActivityStep: Equatable, Sendable, Identifiable {
    public enum Status: Equatable, Sendable { case done, failed }
    public let id: String
    public let title: String
    public let status: Status
    public let tookMs: UInt64

    public init(id: String, title: String, status: Status, tookMs: UInt64) {
        self.id = id; self.title = title; self.status = status; self.tookMs = tookMs
    }
}

/// A gated action waiting for the user's yes or no.
public struct PendingConfirm: Equatable, Sendable {
    public let id: String
    /// Reads naturally, but may quote the target app's own label text: not trusted.
    public let question: String
    public let reason: String
    /// What will actually run, written by the host (`AgentActivity.confirmDetail`), never from
    /// the app's label text: the click target's id and role, or the exact text to type. Show it
    /// through `AgentActivity.displaySafe`.
    public let detail: String
    /// What VoiceOver reads for `detail`: the same, except typing reads "글자 입력 (N자)" so
    /// the text is never spoken aloud.
    public let spokenDetail: String

    public init(id: String, question: String, reason: String, detail: String, spokenDetail: String? = nil) {
        self.id = id; self.question = question; self.reason = reason; self.detail = detail
        self.spokenDetail = spokenDetail ?? detail
    }
}

/// Which System Settings pane fixes a missing permission.
public enum FixLink: Equatable, Sendable { case accessibility, screenRecording }

/// Pure state of the floating bar, reduced from `LiveEvent`s and the host's own signals.
/// No UI types: the views render this, tests drive it directly.
///
/// Typed text is never shown: a `type` step reads "글자 입력 (N자)".
public struct AgentActivity: Equatable, Sendable {
    /// Error text the host's placement guard puts on a click that landed on the bar itself.
    public static let coveredByBarReason = "covered by the Open Skydive bar"

    public private(set) var phase: BarPhase = .idle
    /// Current one-line status.
    public private(set) var line: String = ""
    /// Last command sent.
    public private(set) var command: String = ""
    /// Live transcript while listening.
    public private(set) var transcript: String = ""
    /// This command's executed steps.
    public private(set) var steps: [ActivityStep] = []
    /// Last executed step number.
    public private(set) var stepNumber: UInt32 = 0
    public private(set) var summary: String?
    /// Command sent -> finished.
    public private(set) var elapsedMs: UInt64?
    public private(set) var firstActionMs: UInt64?
    public private(set) var confirm: PendingConfirm?
    /// Placement rule: true from a click blocked by the bar until the phase returns to `.idle`.
    public private(set) var coveredByBar = false
    /// Set with `.error` when a permission is missing.
    public private(set) var fix: FixLink?

    private var commandSentAt: Date?
    private var phaseBeforeListening: BarPhase = .idle

    public init() {}

    public mutating func startListening() {
        if phase != .listening { phaseBeforeListening = phase }
        phase = .listening
        transcript = ""
    }

    public mutating func heard(_ text: String) { transcript = text }

    /// Back to the phase before listening (idle unless the agent was acting).
    public mutating func stopListening() {
        guard phase == .listening else { return }
        phase = phaseBeforeListening
        transcript = ""
        if phase == .idle { coveredByBar = false }
    }

    public mutating func commandSent(_ text: String, at: Date) {
        command = text
        commandSentAt = at
        steps = []
        stepNumber = 0
        summary = nil
        elapsedMs = nil
        firstActionMs = nil
        confirm = nil
        coveredByBar = false
        fix = nil
        transcript = ""
        phase = .acting
        line = "생각하는 중"
    }

    public mutating func apply(_ event: LiveEvent, at: Date, label: (String) -> String?) {
        switch event {
        case .state(let s):
            switch s {
            case "acting": if phase == .idle || phase == .paused { phase = .acting }
            case "paused":
                phase = .paused
                line = "멈췄어요 · 이어서 말하면 계속해요"
            case "idle": if phase == .acting { becomeIdle() }
            default: break
            }
        case .observed:
            line = "화면 보는 중"
        case .actionExecuted(let id, let step, let action, let outcome, _, let tookMs):
            let title = Self.title(for: action, label: label)
            steps.append(ActivityStep(id: id, title: title, status: outcome.ok ? .done : .failed, tookMs: tookMs))
            stepNumber = step
            line = title
            if !outcome.ok, outcome.error?.contains(Self.coveredByBarReason) == true { coveredByBar = true }
        case .confirmWithdrawn(let id):
            if confirm?.id == id { confirmEnded() }
        case .metrics(let m):
            if let first = m.firstActionMs { firstActionMs = first }
        case .finished(let text, _, let ok):
            summary = text
            line = text
            confirm = nil
            elapsedMs = commandSentAt.map { UInt64(max(0, at.timeIntervalSince($0) * 1000).rounded()) }
            phase = .done(ok: ok)
        case .error(let message):
            fail(message)
        case .agentExited:
            fail("에이전트가 종료됐어요")
        // The confirm dialog is driven by `confirmRequested` / `confirmEnded` from the gate.
        case .ready, .actionDropped, .confirmRequested, .confirmAnswered, .log, .unknownMessage:
            break
        }
    }

    /// `detail` is the canonical description from `confirmDetail(for:role:)`, shown under the
    /// question so an app-supplied label cannot be the only thing the user judges.
    public mutating func confirmRequested(id: String, action: Action, reason: String, detail: String,
                                          label: (String) -> String?) {
        let question: String
        if case .click(let target) = action.kind, let text = label(target) {
            question = "‘\(Self.clip(text, 40))’ 버튼을 누를까요?"
        } else {
            question = "\(Self.title(for: action, label: label)) 할까요?"
        }
        let spoken: String
        if case .typeText = action.kind { spoken = Self.title(for: action, label: label) } else { spoken = detail }
        confirm = PendingConfirm(id: id, question: question, reason: reason, detail: detail, spokenDetail: spoken)
        line = question
        phase = .confirm
    }

    public mutating func confirmEnded() {
        confirm = nil
        phase = .acting
    }

    public mutating func fail(_ message: String, fix: FixLink? = nil) {
        phase = .error
        line = message
        self.fix = fix
        confirm = nil
    }

    /// `.done` / `.paused` / `.error` fade back to `.idle`.
    public mutating func expire() {
        switch phase {
        case .done, .paused, .error: becomeIdle()
        default: break
        }
    }

    private mutating func becomeIdle() {
        phase = .idle
        coveredByBar = false
        fix = nil
    }

    /// Shown for a click target whose role is missing or not a plain allowlisted name.
    public static let unknownRole = "element"

    /// The host's own description of a gated action, for the confirm prompt. A click: the
    /// target's id first, then its role ("e12 · button"), so the id can never be cut off; `role`
    /// should already be allowlisted (`AXDesktop.role(forId:)`), and anything but lowercase ASCII
    /// letters shows as `unknownRole`. Typing: the exact text, quoted (the user must judge it; the
    /// bar line and the step list never show it). Other kinds: `compactDescription` without the
    /// " [irreversible]" marker.
    public static func confirmDetail(for action: Action, role: String?) -> String {
        switch action.kind {
        case .click(let target):
            guard let role else { return target }
            let plain = !role.isEmpty && role.unicodeScalars.allSatisfy { ("a"..."z").contains($0) }
            return "\(target) · \(plain ? role : unknownRole)"
        case .typeText(let text):
            return "\"\(text)\""
        default:
            let s = action.compactDescription
            let marker = " [irreversible]"
            return s.hasSuffix(marker) ? String(s.dropLast(marker.count)) : s
        }
    }

    /// `text` made safe to show on one line: line breaks become ⏎ and tabs ⇥; every other control
    /// or format character (categories Cc, Cf, Zl, Zp, and U+0085: bidi overrides, zero-width
    /// characters, line/paragraph separators) becomes a visible "⟨U+XXXX⟩", so what is shown is
    /// what will run. Longer than `max` characters: cut between characters (never inside an
    /// escape) and ended with "… (총 N자)", N being the original text's character count.
    public static func displaySafe(_ text: String, max: Int) -> String {
        var out = ""
        var shown = 0
        for ch in text {
            let unit = visible(ch)
            if shown + unit.count > max { return out + "… (총 \(text.count)자)" }
            out += unit
            shown += unit.count
        }
        return out
    }

    /// One character of `displaySafe`: line breaks and tabs flattened, control and format
    /// scalars escaped, anything else as is.
    private static func visible(_ ch: Character) -> String {
        if ch == "\r\n" || ch == "\n" || ch == "\r" { return "⏎" }
        if ch == "\t" { return "⇥" }
        var out = ""
        for scalar in ch.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator:
                out += "⟨U+\(String(format: "%04X", scalar.value))⟩"
            default:
                out += scalar.value == 0x85 ? "⟨U+0085⟩" : String(scalar)
            }
        }
        return out
    }

    public static func title(for action: Action, label: (String) -> String?) -> String {
        switch action.kind {
        case .click(let target):
            if let text = label(target) { return "‘\(clip(text, 40))’ 누름" }
            return "요소 누름"
        case .typeText(let text): return "글자 입력 (\(text.count)자)"
        case .key(let keys): return "키 \(keys)"
        case .scroll: return "스크롤"
        case .openApp(let name): return "‹\(clip(name, 40))› 여는 중"
        case .wait: return "기다리는 중"
        case .done: return "마무리"
        case .ask: return "질문"
        case .unknown(let name): return "동작 \(name)"
        }
    }

    /// At most `max` characters, the last one "…" when cut.
    private static func clip(_ s: String, _ max: Int) -> String {
        s.count <= max ? s : String(s.prefix(max - 1)) + "…"
    }
}
