// What the floating bar shows in each state, plus its small parts (step chip, level meter, buttons)
// and the shims that keep macOS 14 effects behind availability checks. `BarView` picks the face
// and draws the glass around it.
#if os(macOS)
import SwiftUI
import SkydiveKit

// MARK: Faces

/// ① 대기: dimmed orb, the hotkey hint, and a keyboard button that opens the expanded field.
struct IdleFace: View {
    let phase: BarPhase
    let status: BarStatus
    let onKeyboard: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            HStack(spacing: 9) {
                Orb(phase: phase, level: 0, size: 24)
                Text("말하려면").font(.barSecondary).foregroundStyle(.secondary)
                KeyCap(text: "⌥Space")
            }
            .barStatus(status)
            Button(action: onKeyboard) {
                Image(systemName: "keyboard").font(.system(size: 10, weight: .medium))
            }
            .buttonStyle(BarIconButtonStyle())
            .help("글로 입력")
            .accessibilityLabel("글로 입력")
        }
    }
}

/// ② 듣는 중: the orb breathes with the voice, the transcript grows, a level meter on the right.
struct ListeningFace: View {
    let phase: BarPhase
    let transcript: String
    let level: Float
    let status: BarStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 9) {
            Orb(phase: phase, level: level, size: 28)
            if transcript.isEmpty {
                Image(systemName: "mic.fill").font(.system(size: 11))
                    .barPulse(active: !reduceMotion)
                Text("듣고 있어요").font(.barTitle).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 0) {
                    Text(transcript).lineLimit(1).truncationMode(.head)
                    Text("…").opacity(0.5)
                }
                .font(.barTitle)
            }
            Spacer(minLength: 8)
            LevelMeter(level: level)
        }
        .barStatus(status)
    }
}

/// ③ 작업 중: what the agent does now, the spoken command under it, the step counter and Stop.
struct ActingFace: View {
    let activity: AgentActivity
    let status: BarStatus
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            HStack(spacing: 9) {
                Orb(phase: activity.phase, level: 0, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    BarLine(text: activity.line)
                    if !activity.command.isEmpty {
                        Text("“\(activity.command)”").font(.barSecondary).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
            }
            .barStatus(status)
            StepChip(stepNumber: activity.stepNumber, stepCount: activity.steps.count)
            Button(action: onStop) {
                HStack(spacing: 4) {
                    Image(systemName: "stop.fill").font(.system(size: 8))
                    Text("멈춤")
                }
            }
            .buttonStyle(BarButtonStyle(kind: .secondary))
            .accessibilityLabel("멈춤")
        }
    }
}

/// ④ 확인 요청: amber orb, the question and reason, Deny (primary) then Allow. No keyboard path:
/// no shortcuts, not focusable. Arming is the gate's job; the buttons only report the answer.
struct ConfirmFace: View {
    let activity: AgentActivity
    let status: BarStatus
    let onConfirm: (Bool) -> Void

    var body: some View {
        HStack(spacing: 9) {
            HStack(spacing: 9) {
                Orb(phase: activity.phase, level: 0, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    BarLine(text: activity.confirm?.question ?? activity.line)
                    if let reason = activity.confirm?.reason, !reason.isEmpty {
                        Text(reason).font(.barSecondary).foregroundStyle(.secondary).lineLimit(1)
                            .help(reason)
                    }
                    // What will actually run, from the host (role and id, or the exact text to
                    // type): the question above may quote the app's own label.
                    if let confirm = activity.confirm, !confirm.detail.isEmpty {
                        ConfirmDetailLine(display: confirm.detailDisplay(max: BarFormat.confirmDetailLength))
                    }
                }
                Spacer(minLength: 8)
            }
            .barStatus(status)
            Button("거부") { onConfirm(false) }
                .buttonStyle(BarButtonStyle(kind: .primary))
                .focusable(false)
            Button("허용") { onConfirm(true) }
                .buttonStyle(BarButtonStyle(kind: .secondary))
                .focusable(false)
        }
    }
}

/// The confirm prompt's canonical detail: the escaped text, forced left-to-right (the string is
/// isolated with LRI…PDI and laid out LTR, so right-to-left characters can't reorder what will
/// run), then its notes ("(N자)", "(총 N자)", "(RTL 포함)"), which never truncate. If SwiftUI still
/// has to shorten the text, the always-shown length tells the user something is hidden.
struct ConfirmDetailLine: View {
    let display: ConfirmDetailDisplay

    /// Isolates `text` as left-to-right at render time only (not counted, not escaped).
    private static func isolated(_ text: String) -> String { "\u{2066}\(text)\u{2069}" }

    var body: some View {
        HStack(spacing: 4) {
            Text(Self.isolated(display.body))
                .lineLimit(1).minimumScaleFactor(0.6).truncationMode(.middle)
            if let note = display.note {
                Text(note).fixedSize().layoutPriority(1)
            }
        }
        .font(.barSecondary.monospaced())
        .foregroundStyle(.secondary)
        .environment(\.layoutDirection, .leftToRight)
        .clipped()
        .help(Self.isolated(display.full))
    }
}

/// ⑥ 완료, and the short-lived paused and error pills: orb, one line, and the run's numbers
/// (done) or a button to the System Settings pane that fixes a missing permission (error).
struct OutcomeFace: View {
    let activity: AgentActivity
    let status: BarStatus
    let onFix: (FixLink) -> Void

    var body: some View {
        HStack(spacing: 9) {
            HStack(spacing: 9) {
                Orb(phase: activity.phase, level: 0, size: 24)
                BarLine(text: line)
                if case .done = activity.phase,
                   let stats = BarFormat.doneStats(stepNumber: activity.stepNumber, elapsedMs: activity.elapsedMs) {
                    Text(stats).font(.barSecondary.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .barStatus(status)
            if activity.phase == .error, let fix = activity.fix {
                Spacer(minLength: 8)
                Button("설정 열기") { onFix(fix) }
                    .buttonStyle(BarButtonStyle(kind: .primary))
            }
        }
    }

    private var line: String {
        if case .done = activity.phase, activity.line.isEmpty { return "끝났어요" }
        return activity.line
    }
}

/// ⑤ 펼친 상태: this conversation's last steps with timings, the current line, a field to type a
/// command or correction, the time to first action, and "새 대화". Clicking the list collapses it
/// (through `onTapBar`); Escape in the field collapses it too.
struct ExpandedFace: View {
    let activity: AgentActivity
    let level: Float
    /// Disables "새 대화" while the agent acts, like the menu item.
    let acting: Bool
    @Binding var expanded: Bool
    @Binding var typed: String
    var focus: FocusState<Bool>.Binding
    @Binding var focusOnAppear: Bool
    let onTapBar: () -> Void
    let onSubmit: () -> Void
    let onNewConversation: () -> Void
    let onFix: (FixLink) -> Void

    static let maxSteps = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if !activity.command.isEmpty {
                        Text("“\(activity.command)”").font(.barSecondary).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("새 대화", action: onNewConversation)
                        .buttonStyle(BarButtonStyle(kind: .secondary))
                        .disabled(acting)
                        .opacity(acting ? 0.4 : 1) // BarButtonStyle doesn't dim a disabled button
                }
                ForEach(Array(activity.steps.suffix(Self.maxSteps))) { StepRow(step: $0) }
                currentRow
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTapBar)
            .accessibilityElement(children: .contain)

            HStack(spacing: 9) {
                Orb(phase: activity.phase, level: level, size: 18)
                TextField("", text: $typed, prompt: Text("이어서 말하거나 입력하세요…"))
                    .textFieldStyle(.plain)
                    .font(.barStep)
                    .focused(focus)
                    .onSubmit(onSubmit)
                    .onExitCommand { expanded = false }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(0.22)))
                    .accessibilityLabel("명령 입력")
                if let ms = activity.firstActionMs {
                    Text("첫 동작 \(BarFormat.seconds(ms, decimals: 2))s")
                        .font(.barSecondary.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
        }
        .task {
            guard focusOnAppear else { return }
            focusOnAppear = false
            focus.wrappedValue = true
        }
        .onDisappear { focus.wrappedValue = false }
    }

    /// The live line under the steps: running (●) while acting, else the outcome.
    @ViewBuilder
    private var currentRow: some View {
        switch activity.phase {
        case .acting:
            HStack(spacing: 7) {
                Text("●")
                BarLine(text: activity.line)
            }
            .font(.barStep).foregroundStyle(Color.barRunning)
        case .done:
            HStack(spacing: 7) {
                BarLine(text: activity.line)
                if let stats = BarFormat.doneStats(stepNumber: activity.stepNumber, elapsedMs: activity.elapsedMs) {
                    Text("· \(stats)").opacity(0.55).fixedSize()
                }
            }
            .font(.barStep)
        case .paused:
            BarLine(text: activity.line).font(.barStep).foregroundStyle(.secondary)
        case .error:
            HStack(spacing: 8) {
                Text(activity.line).font(.barStep).foregroundStyle(Color.barFailed)
                    .fixedSize(horizontal: false, vertical: true)
                if let fix = activity.fix {
                    Spacer(minLength: 8)
                    Button("설정 열기") { onFix(fix) }.buttonStyle(BarButtonStyle(kind: .primary))
                }
            }
        case .idle, .listening, .confirm:
            EmptyView()
        }
    }
}

// MARK: Parts

/// The bar's status group (orb and text): one accessibility element reading the current line,
/// activated like a click on the bar when the bar takes clicks.
struct BarStatus {
    let label: String
    let onTap: (() -> Void)?
}

extension View {
    func barStatus(_ status: BarStatus) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(status.label)
            .modifier(BarStatusAction(onTap: status.onTap))
    }

    /// A click anywhere on the view, only when `action` is set (so the expanded panel's field
    /// never sits under a tap gesture).
    @ViewBuilder
    func barTap(_ action: (() -> Void)?) -> some View {
        if let action { onTapGesture(perform: action) } else { self }
    }
}

private struct BarStatusAction: ViewModifier {
    let onTap: (() -> Void)?

    func body(content: Content) -> some View {
        if let onTap {
            content.accessibilityAddTraits(.isButton).accessibilityAction(.default, onTap)
        } else {
            content
        }
    }
}

/// One status line that crossfades in place when its text changes: old and new text overlap in
/// their own ZStack, so the parent stack never lays out both. No animation with Reduce Motion.
struct BarLine: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            Text(text).font(.barTitle).lineLimit(1)
                .id(text)
                .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: text)
        .help(text)
    }
}

/// "N단계" with a checkmark that bounces per finished step; a waveform before the first step.
struct StepChip: View {
    let stepNumber: UInt32
    let stepCount: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            if stepNumber == 0 {
                Image(systemName: "waveform").barVariableColor(active: !reduceMotion)
            } else {
                Image(systemName: "checkmark").barBounce(value: reduceMotion ? 0 : stepCount)
                Text("\(stepNumber)단계").barNumericText(Double(stepNumber))
            }
        }
        .font(.barChip.monospacedDigit())
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(.white.opacity(0.18)))
        .fixedSize()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: stepNumber)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stepNumber == 0 ? "준비 중" : "\(stepNumber)단계")
    }
}

/// One finished step in the expanded list: ✓ done (green) or ✕ failed (red), and how long it took.
struct StepRow: View {
    let step: ActivityStep

    var body: some View {
        HStack(spacing: 7) {
            Text(step.status == .done ? "✓" : "✕")
            Text(step.title).lineLimit(1)
            Text("· \(BarFormat.seconds(step.tookMs, decimals: 1))s").opacity(0.55).fixedSize()
        }
        .font(.barStep.monospacedDigit())
        .foregroundStyle(step.status == .done ? Color.barDone : Color.barFailed)
        .accessibilityElement(children: .combine)
    }
}

/// Six bars that follow the microphone level.
struct LevelMeter: View {
    let level: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let profile: [CGFloat] = [0.38, 0.81, 0.56, 1, 0.44, 0.69]

    var body: some View {
        let gain = 0.2 + 0.8 * CGFloat(min(max(level, 0), 1))
        HStack(spacing: 2) {
            ForEach(Self.profile.indices, id: \.self) { i in
                Capsule().fill(.white).frame(width: 2.5, height: max(3, 16 * Self.profile[i] * gain))
            }
        }
        .frame(height: 16)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: level)
        .accessibilityHidden(true)
    }
}

struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text).font(.barChip)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.18)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(.white.opacity(0.25), lineWidth: 1))
    }
}

/// Pill buttons from the mockups: primary is filled white with dark text, secondary is glassy.
struct BarButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }
    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: kind == .primary ? .semibold : .regular))
            .foregroundStyle(kind == .primary ? Color(barHex: 0x1d1b3a) : Color.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(Capsule().fill(kind == .primary ? Color.white : Color.white.opacity(0.2)))
            .overlay(Capsule().stroke(.white.opacity(kind == .primary ? 0 : 0.3), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
            .fixedSize()
    }
}

struct BarIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(Circle().fill(.white.opacity(configuration.isPressed ? 0.3 : 0.15)))
            .contentShape(Circle())
    }
}

enum BarFormat {
    /// The confirm prompt's detail line is cut here; its tooltip shows all of it. About what fits
    /// beside the buttons and notes: 32 Latin characters at the monospaced 11 pt font, or 32 wide
    /// (Korean) ones once shrunk to ~0.7, so `safeDisplay` cuts before SwiftUI has to.
    static let confirmDetailLength = 32

    /// Milliseconds as seconds with `decimals` places ("1.2").
    static func seconds(_ ms: UInt64, decimals: Int) -> String {
        String(format: "%.\(decimals)f", Double(ms) / 1000)
    }

    /// "N단계 · X초" for a finished run; either part is left out when there is nothing to say.
    static func doneStats(stepNumber: UInt32, elapsedMs: UInt64?) -> String? {
        var parts: [String] = []
        if stepNumber > 0 { parts.append("\(stepNumber)단계") }
        if let elapsedMs { parts.append("\(seconds(elapsedMs, decimals: 1))초") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension Font {
    static let barTitle = Font.system(size: 13)
    static let barSecondary = Font.system(size: 11)
    static let barStep = Font.system(size: 11.5)
    static let barChip = Font.system(size: 10.5, weight: .medium)
}

extension Color {
    static let barDone = Color(barHex: 0x86efac)
    static let barRunning = Color(barHex: 0xc4b5fd)
    static let barFailed = Color(barHex: 0xfca5a5)
}

// MARK: Availability shims (symbol effects, numeric text and the spring are macOS 14+)

extension View {
    @ViewBuilder
    func barPulse(active: Bool) -> some View {
        if #available(macOS 14, *) { symbolEffect(.pulse, isActive: active) } else { self }
    }

    @ViewBuilder
    func barVariableColor(active: Bool) -> some View {
        if #available(macOS 14, *) { symbolEffect(.variableColor.iterative, isActive: active) } else { self }
    }

    @ViewBuilder
    func barBounce<V: Equatable>(value: V) -> some View {
        if #available(macOS 14, *) { symbolEffect(.bounce, value: value) } else { self }
    }

    @ViewBuilder
    func barNumericText(_ value: Double) -> some View {
        if #available(macOS 14, *) { contentTransition(.numericText(value: value)) } else { self }
    }
}

extension Animation {
    /// The bar's morph spring.
    static var barSpring: Animation {
        if #available(macOS 14, *) { return .spring(duration: 0.35, bounce: 0.2) }
        return .spring(response: 0.35, dampingFraction: 0.8)
    }
}
#endif
