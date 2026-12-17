// The floating bar: one glass shape at the bottom of the screen that morphs between the agent's
// states (idle, listening, acting, confirm, done, paused, error) and the expanded panel the user
// opens by clicking it. It only renders `AgentActivity` and reports clicks through callbacks; the
// model decides what a click means. The per-state contents live in BarStates.swift.
//
// Typed text never shows here: lines and step titles come from `AgentActivity`, which already
// reduces a `type` step to "글자 입력 (N자)".
#if os(macOS)
import AppKit
import SwiftUI
import SkydiveKit

/// What the bar shows: the agent's phase, or the expanded panel. Confirm and listening win over
/// expanded, since they need the user's attention or voice right now.
enum BarFace: Hashable {
    case idle, listening, acting, confirm, expanded, done, paused, error

    init(phase: BarPhase, expanded: Bool) {
        switch phase {
        case .confirm: self = .confirm
        case .listening: self = .listening
        case _ where expanded: self = .expanded
        case .idle: self = .idle
        case .acting: self = .acting
        case .done: self = .done
        case .paused: self = .paused
        case .error: self = .error
        }
    }
}

struct BarView: View {
    let activity: AgentActivity
    /// Microphone level, 0…1.
    let level: Float
    /// The agent is acting (`HUDModel.acting`): "새 대화" is disabled, as in the menu.
    let acting: Bool
    @Binding var expanded: Bool
    @Binding var typed: String
    let onTapBar: () -> Void
    let onKeyboard: () -> Void
    let onStop: () -> Void
    let onConfirm: (Bool) -> Void
    let onSubmit: () -> Void
    let onFieldFocus: (Bool) -> Void
    let onNewConversation: () -> Void
    let onFix: (FixLink) -> Void

    /// Clear margin around the glass so its shadow is not clipped by the panel. The glass itself is
    /// the view's size minus this on every side.
    static let outerMargin: CGFloat = 14
    /// A fixed width, so wrapped text in the panel measures the same as it lays out.
    static let expandedWidth: CGFloat = 380

    @Namespace private var morph
    @FocusState private var fieldFocused: Bool
    /// Set by the keyboard button: focus the field once the expanded panel appears.
    @State private var focusFieldOnExpand = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(activity: AgentActivity, level: Float, acting: Bool, expanded: Binding<Bool>, typed: Binding<String>,
         onTapBar: @escaping () -> Void, onKeyboard: @escaping () -> Void, onStop: @escaping () -> Void,
         onConfirm: @escaping (Bool) -> Void, onSubmit: @escaping () -> Void,
         onFieldFocus: @escaping (Bool) -> Void, onNewConversation: @escaping () -> Void,
         onFix: @escaping (FixLink) -> Void) {
        self.activity = activity
        self.level = level
        self.acting = acting
        self._expanded = expanded
        self._typed = typed
        self.onTapBar = onTapBar
        self.onKeyboard = onKeyboard
        self.onStop = onStop
        self.onConfirm = onConfirm
        self.onSubmit = onSubmit
        self.onFieldFocus = onFieldFocus
        self.onNewConversation = onNewConversation
        self.onFix = onFix
    }

    private var face: BarFace { BarFace(phase: activity.phase, expanded: expanded) }

    var body: some View {
        BarGlassContainer {
            ZStack {
                content
                    .padding(insets)
                    .frame(width: face == .expanded ? Self.expandedWidth : nil)
                    .frame(minWidth: width.min, maxWidth: width.max)
                    .contentShape(shape)
                    .barTap(tapsWholeBar ? onTapBar : nil)
                    .barGlass(shape, tint: tint)
                    .barMorphID("bar", in: morph, enabled: !reduceMotion)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Open Skydive")
                    .id(face)
                    .transition(.opacity)
            }
        }
        .padding(Self.outerMargin)
        .environment(\.colorScheme, .dark)
        .animation(morphAnimation, value: activity.phase)
        .animation(morphAnimation, value: expanded)
        .onChange(of: fieldFocused) { onFieldFocus($0) }
        // A keyboard-button request that never reached the field must not focus it on a later,
        // unrelated expand.
        .onChange(of: expanded) { if !$0 { focusFieldOnExpand = false } }
        .task(id: activity.confirm?.id) { announceConfirm() }
    }

    @ViewBuilder
    private var content: some View {
        let status = BarStatus(label: accessibilityLine, onTap: tapsWholeBar ? onTapBar : nil)
        switch face {
        case .idle:
            IdleFace(phase: activity.phase, status: status) {
                focusFieldOnExpand = true
                onKeyboard()
            }
        case .listening:
            ListeningFace(phase: activity.phase, transcript: activity.transcript, level: level, status: status)
        case .acting:
            ActingFace(activity: activity, status: status, onStop: onStop)
        case .confirm:
            ConfirmFace(activity: activity, status: status, onConfirm: onConfirm)
        case .done, .paused, .error:
            OutcomeFace(activity: activity, status: status, onFix: onFix)
        case .expanded:
            ExpandedFace(activity: activity, level: level, acting: acting, expanded: $expanded, typed: $typed,
                         focus: $fieldFocused, focusOnAppear: $focusFieldOnExpand,
                         onTapBar: onTapBar, onSubmit: onSubmit, onNewConversation: onNewConversation,
                         onFix: onFix)
        }
    }

    // MARK: Per-face shape, size and tint (from the approved mockups)

    private var shape: RoundedRectangle {
        // 24 pt on a short bar clamps to a capsule; the expanded panel keeps rounder corners.
        RoundedRectangle(cornerRadius: face == .expanded ? 20 : 24, style: .continuous)
    }

    private var insets: EdgeInsets {
        switch face {
        case .idle: return EdgeInsets(top: 7, leading: 8, bottom: 7, trailing: 8)
        case .listening: return EdgeInsets(top: 9, leading: 9, bottom: 9, trailing: 14)
        case .acting, .confirm: return EdgeInsets(top: 8, leading: 9, bottom: 8, trailing: 9)
        case .done, .paused: return EdgeInsets(top: 8, leading: 9, bottom: 8, trailing: 14)
        case .error: return EdgeInsets(top: 8, leading: 9, bottom: 8, trailing: activity.fix == nil ? 14 : 9)
        case .expanded: return EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        }
    }

    /// The collapsed glass grows with its one-line text between these widths; longer lines truncate.
    private var width: (min: CGFloat?, max: CGFloat?) {
        switch face {
        case .idle, .expanded: return (nil, nil)
        case .listening: return (300, 440)
        case .acting: return (320, 460)
        case .confirm: return (340, 480)
        case .done, .paused, .error: return (nil, 460)
        }
    }

    private var tint: Color? {
        switch face {
        case .confirm: return .orbAmber.opacity(0.35)
        case .error: return Color(barHex: 0xf87171).opacity(0.35)
        default: return nil
        }
    }

    /// Per the spec's click table: confirm reacts only to its buttons, and the expanded panel
    /// collapses from its step list (its field takes clicks of its own).
    private var tapsWholeBar: Bool { face != .confirm && face != .expanded }

    private var morphAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .barSpring
    }

    // MARK: Accessibility

    /// What VoiceOver reads for the bar: the current line, or the transcript while listening.
    private var accessibilityLine: String {
        switch face {
        case .idle: return "말하려면 ⌥Space"
        case .listening: return activity.transcript.isEmpty ? "듣고 있어요" : activity.transcript
        case .confirm:
            // The question may quote the app's own label; the host's detail follows it.
            guard let confirm = activity.confirm else { return activity.line }
            // Typing reads "글자 입력 (N자)", never the text itself.
            let detail = AgentActivity.displaySafe(confirm.spokenDetail, max: .max)
            return detail.isEmpty ? confirm.question : "\(confirm.question) \(detail)"
        default: return activity.line.isEmpty ? "Open Skydive" : activity.line
        }
    }

    private func announceConfirm() {
        guard activity.confirm != nil else { return }
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: accessibilityLine,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
#endif
