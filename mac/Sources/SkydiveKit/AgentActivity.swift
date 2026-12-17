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
    /// The exact text, when the gated action types; the prompt shows it with its length.
    public let typedText: String?

    public init(id: String, question: String, reason: String, detail: String, spokenDetail: String? = nil,
                typedText: String? = nil) {
        self.id = id; self.question = question; self.reason = reason; self.detail = detail
        self.spokenDetail = spokenDetail ?? detail
        self.typedText = typedText
    }

    /// The detail line as the prompt shows it, at most `max` characters before its notes. Typing:
    /// the escaped text in quotes, always with its length ("(N자)", or "(총 N자)" when cut, the
    /// same count as "글자 입력 (N자)"); when the typed text has characters made of several
    /// scalars, the scalar count too ("(N자 · 코드포인트 M개)"), so collapsed marks cannot
    /// understate what will be typed. Otherwise `detail` escaped, with "(총 N자)" only when cut.
    /// "(RTL 포함)" is added when the text has right-to-left characters. `full` (the tooltip)
    /// never collapses combining marks.
    public func detailDisplay(max: Int) -> ConfirmDetailDisplay {
        let source = typedText ?? detail
        let shown = AgentActivity.safeDisplay(source, max: max)
        let all = AgentActivity.safeDisplay(source, max: .max, collapseMarks: false)
        let quoted: (String) -> String = { typedText == nil ? $0 : "\"\($0)\"" }
        let scalars = typedText != nil && shown.scalarCount != shown.count
            ? " · 코드포인트 \(shown.scalarCount)개" : ""
        var notes: [String] = []
        if shown.isCut {
            notes.append("(총 \(shown.count)자\(scalars))")
        } else if typedText != nil {
            notes.append("(\(shown.count)자\(scalars))")
        }
        if shown.hasRightToLeft { notes.append("(RTL 포함)") }
        return ConfirmDetailDisplay(body: quoted(shown.text),
                                    note: notes.isEmpty ? nil : notes.joined(separator: " "),
                                    full: quoted(all.text))
    }
}

/// The confirm prompt's detail line, ready to render: `body` may be cut (ending in "…"), `note`
/// carries the length and RTL markers and must never be truncated, `full` is for a tooltip.
public struct ConfirmDetailDisplay: Equatable, Sendable {
    public let body: String
    public let note: String?
    public let full: String
}

/// Text escaped for display (`AgentActivity.safeDisplay`) and what the cut left out.
public struct SafeDisplay: Equatable, Sendable {
    /// The escaped text, at most `max` characters before a final "…" added when cut.
    public let text: String
    public let isCut: Bool
    /// The original text's character count.
    public let count: Int
    /// The original text's Unicode scalar (code point) count; above `count` when a character is
    /// built from several scalars (combining marks, joiners, CRLF).
    public let scalarCount: Int
    /// The original text has right-to-left characters (`AgentActivity.containsRightToLeft`).
    public let hasRightToLeft: Bool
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
        var spoken = detail
        var typed: String?
        if case .typeText(let text) = action.kind {
            spoken = Self.title(for: action, label: label)
            typed = text
        }
        confirm = PendingConfirm(id: id, question: question, reason: reason, detail: detail, spokenDetail: spoken,
                                 typedText: typed)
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

    /// `text` made safe to show on one line (see `safeDisplay`), with " (총 N자)" after a cut and
    /// " (RTL 포함)" when it has right-to-left characters.
    public static func displaySafe(_ text: String, max: Int) -> String {
        let d = safeDisplay(text, max: max)
        var out = d.text
        if d.isCut { out += " (총 \(d.count)자)" }
        if d.hasRightToLeft { out += " (RTL 포함)" }
        return out
    }

    /// `text` made safe to show on one line, so what is shown is what will run: line breaks
    /// become ⏎ and tabs ⇥; control and format characters (Cc, Cf, Zl, Zp: bidi overrides,
    /// zero-width characters, line/paragraph separators), U+0085 and blank-looking characters
    /// (`blankScalars`) become a visible "⟨U+XXXX⟩", every one of them, wherever it sits. With
    /// `collapseMarks`, a run of more than `maxCombiningMarksPerRun` consecutive combining marks
    /// (Mn, Mc, Me) keeps its first ones and shows the rest as "⟨+N⟩", N the marks hidden from
    /// that run; nothing else is ever collapsed. Longer than `max` characters: cut between
    /// characters (never inside an escape) and ended with "…".
    public static func safeDisplay(_ text: String, max: Int, collapseMarks: Bool = true) -> SafeDisplay {
        var out = ""
        var shown = 0
        var cut = false
        for ch in text {
            let unit = visible(ch, collapseMarks: collapseMarks)
            if shown + unit.count > max { cut = true; break }
            out += unit
            shown += unit.count
        }
        return SafeDisplay(text: cut ? out + "…" : out, isCut: cut, count: text.count,
                           scalarCount: text.unicodeScalars.count,
                           hasRightToLeft: containsRightToLeft(text))
    }

    /// Whether `text` has a right-to-left character (bidi class R or AL), which can reorder its
    /// neighbours on screen. Swift has no bidi-class API, so this goes by Unicode blocks: Hebrew,
    /// Arabic, Syriac, Thaana, NKo, Samaritan, Mandaic, Arabic Supplement/Extended
    /// (U+0590–U+08FF), the Hebrew and Arabic presentation forms (U+FB1D–U+FDFF,
    /// U+FE70–U+FEFE; U+FEFF is the BOM, not RTL) and the RTL ranges U+10800–U+10FFF and
    /// U+1E800–U+1EFFF.
    public static func containsRightToLeft(_ text: String) -> Bool {
        text.unicodeScalars.contains { s in
            switch s.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFE, 0x10800...0x10FFF, 0x1E800...0x1EFFF:
                return true
            default:
                return false
            }
        }
    }

    /// Consecutive combining marks shown before the rest of the run collapse into "⟨+N⟩".
    public static let maxCombiningMarksPerRun = 4

    /// Characters that look blank or invisible without being control or format characters:
    /// Hangul fillers, Braille blank, no-break and typographic spaces.
    static let blankScalars: Set<UInt32> = Set([0x3164, 0x115F, 0x1160, 0xFFA0, 0x2800, 0x00A0, 0x202F, 0x205F,
                                                0x3000] + Array(0x2000...0x200A))

    /// One character of `safeDisplay`. Every scalar goes through `visible(_:)` (shown or escaped)
    /// except combining marks past the cap in their run, which only add to that run's "⟨+N⟩".
    private static func visible(_ ch: Character, collapseMarks: Bool) -> String {
        if ch == "\r\n" || ch == "\n" || ch == "\r" { return "⏎" }
        if ch == "\t" { return "⇥" }
        var out = ""
        var run = 0      // consecutive combining marks so far
        var hidden = 0   // of those, collapsed
        func flush() {
            if hidden > 0 { out += "⟨+\(hidden)⟩" }
            run = 0; hidden = 0
        }
        for scalar in ch.unicodeScalars {
            if isCombiningMark(scalar) {
                run += 1
                if collapseMarks && run > maxCombiningMarksPerRun { hidden += 1; continue }
            } else {
                flush()
            }
            out += visible(scalar)
        }
        flush()
        return out
    }

    private static func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    private static func visible(_ scalar: Unicode.Scalar) -> String {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator:
            return escaped(scalar)
        default:
            return scalar.value == 0x85 || blankScalars.contains(scalar.value) ? escaped(scalar) : String(scalar)
        }
    }

    private static func escaped(_ scalar: Unicode.Scalar) -> String {
        "⟨U+\(String(format: "%04X", scalar.value))⟩"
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
        case .clickAt(_, _, let button, let count):
            return button == "right" ? "화면 지점 오른쪽 클릭" : (count ?? 1) > 1 ? "화면 지점 두 번 클릭" : "화면 지점 클릭"
        case .moveTo: return "포인터 이동"
        case .drag: return "끌어서 이동"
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
