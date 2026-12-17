// The window that holds the floating bar: a borderless, non-activating panel that floats over every
// app and Space. Clicking it never activates Open Skydive, so the app the agent drives keeps its key
// window. The panel becomes key only while the user types in the expanded text field.
// `FloatingBarController` owns the panel, pins it to the bottom or top of a screen with `BarLayout`,
// and resizes it when the SwiftUI content changes size.
//
// Resizing: the hosting view reports the content's ideal size as its intrinsic size
// (`sizingOptions = [.intrinsicContentSize]`) but installs no min/max constraints, so AppKit never
// resizes the panel by itself. The content is laid out at its ideal size (`fixedSize`) whatever the
// panel's frame, and `onGeometryChange` reports when that size changes. The controller then reads
// `fittingSize` on the next main-actor turn and sets the frame. The measured size doesn't depend on
// the frame, so setting the frame can't trigger another resize.
#if os(macOS)
import AppKit
import SwiftUI
import SkydiveMac

/// The bar's panel. Never main; key only while `allowsKey` is set (the user is editing the field).
final class FloatingBarPanel: NSPanel {
    /// Whether the panel may become key. False except while the user edits the text field.
    var allowsKey = false
    /// Called when the panel loses key status while editing for a reason other than `allowsKey`
    /// being cleared first (the user clicked another app or window).
    var onLostKey: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false  // SwiftUI draws the glass's shadow inside BarView.outerMargin.
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    /// A click on the text field makes the panel key first, so the field can take focus (and report
    /// it through `onFieldFocus`). Clicks anywhere else leave the panel non-key.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !allowsKey, hitsEditableText(event) {
            allowsKey = true
            makeKey()
        }
        super.sendEvent(event)
    }

    override func resignKey() {
        let wasEditing = allowsKey
        allowsKey = false
        super.resignKey()
        if wasEditing { onLostKey?() }
    }

    /// Whether the click lands on an editable `NSTextField` (SwiftUI's TextField is backed by one) or
    /// its field editor. SwiftUI buttons and the bar hit-test to the hosting view, so they don't count.
    private func hitsEditableText(_ event: NSEvent) -> Bool {
        guard let content = contentView else { return false }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var view = content.hitTest(point)
        while let v = view, v !== content {
            if let field = v as? NSTextField, field.isEditable { return true }
            if let text = v as? NSTextView, text.isEditable { return true }
            view = v.superview
        }
        return false
    }
}

/// Owns the floating panel: shows and hides it, places it on a screen edge, resizes it to the bar's
/// content, and lets it become key only while the user edits the text field.
@MainActor
final class FloatingBarController {
    private let panel = FloatingBarPanel()
    private let host: FloatingBarHostState
    private let hostingView: NSHostingView<FloatingBarHost>
    private var placement: BarPlacement = .bottom
    private var screen: NSScreen?
    /// The frame last asked for, so an unchanged layout doesn't restart an animation.
    private var targetFrame: CGRect?
    private var resizeScheduled = false
    /// Frame animations started and not yet completed.
    private var framesInFlight = 0
    /// Waiting for the frame to stop moving (`afterFrameSettles`).
    private var settleWaiters: [() -> Void] = []
    /// Flushes the waiters after at most a second even if an animation completion never comes.
    private var settleFallback: Task<Void, Never>?
    /// Settle waits never last longer than this.
    static let settleTimeout: UInt64 = 1_000_000_000

    /// Called when the panel is given a new frame (a move, a resize, another screen), before the
    /// move animates.
    var onFrameChange: (() -> Void)?
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?

    /// Called when the panel loses key status while the user was editing (they clicked elsewhere),
    /// as opposed to `endEditing()`.
    var onLostKey: (() -> Void)? {
        get { panel.onLostKey }
        set { panel.onLostKey = newValue }
    }

    init(rootView: some View) {
        let host = FloatingBarHostState()
        self.host = host
        hostingView = NSHostingView(rootView: FloatingBarHost(state: host, content: AnyView(rootView)))
        hostingView.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hostingView
        host.onContentSizeChange = { [weak self] in self?.contentSizeChanged() }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout(animated: false) }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    var isVisible: Bool { panel.isVisible }

    /// Orders the panel in front without activating the app.
    func show() {
        targetFrame = nil
        layout(animated: false)
        panel.orderFrontRegardless()
    }

    func hide() {
        endEditing()
        panel.orderOut(nil)
    }

    /// Lets the panel become key so the text field gets keystrokes. Does not activate the app.
    func beginEditing() {
        panel.allowsKey = true
        panel.makeKey()
    }

    /// Ends editing: the field gives up focus and the panel stops being key. The caller re-activates
    /// the target app so it gets the key window back. Safe to call repeatedly, and also after the
    /// panel already lost key (`onLostKey`): it still takes focus from the field.
    func endEditing() {
        // Cleared first, so the resign below isn't reported through `onLostKey`.
        panel.allowsKey = false
        panel.makeFirstResponder(nil)
        // Calling `resignKey()` only updates AppKit's bookkeeping; the window server keeps routing
        // keys to the panel. Ordering it out makes the window server pick a new key window, and the
        // panel, unable to become key now, comes back as a plain floating window.
        if panel.isKeyWindow, panel.isVisible {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    /// Pins the bar to `placement` on `screen` (nil keeps the current screen, else `NSScreen.main`).
    /// Moving to another edge or screen jumps; only a size change on the same edge animates.
    func relayout(placement: BarPlacement, screen: NSScreen?) {
        let oldVisible = currentScreen?.visibleFrame
        let samePlacement = placement == self.placement
        self.placement = placement
        if let screen { self.screen = screen }
        host.alignment = placement == .bottom ? .bottom : .top
        layout(animated: samePlacement && currentScreen?.visibleFrame == oldVisible)
    }

    /// Resizes the panel to the content on the next main-actor turn (several changes in one update
    /// coalesce). Called automatically when the content's size changes; safe to call any time.
    func contentSizeChanged() {
        guard !resizeScheduled else { return }
        resizeScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            resizeScheduled = false
            layout(animated: true)
            flushSettleWaitersIfIdle()
        }
    }

    /// Runs `body` once the panel's frame has stopped moving: after the next resize pass and the
    /// frame animation it starts (if any) complete. Content that changes size again later moves
    /// the panel after `body` ran.
    /// Waiters run after at most `settleTimeout` regardless.
    func afterFrameSettles(_ body: @escaping () -> Void) {
        settleWaiters.append(body)
        contentSizeChanged()
        guard settleFallback == nil else { return }
        settleFallback = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.settleTimeout)
            guard !Task.isCancelled, let self else { return }
            settleFallback = nil
            // A completion that never came must not block every later wait: animations here
            // last 0.25 s, so nothing is still in flight after a second.
            framesInFlight = 0
            flushSettleWaiters()
        }
    }

    /// No resize is pending and no frame animation is running.
    var isFrameSettled: Bool { framesInFlight == 0 && !resizeScheduled }

    private func flushSettleWaitersIfIdle() {
        guard framesInFlight == 0, !resizeScheduled else { return }
        flushSettleWaiters()
    }

    private func flushSettleWaiters() {
        guard !settleWaiters.isEmpty else { return }
        settleFallback?.cancel()
        settleFallback = nil
        let waiters = settleWaiters
        settleWaiters = []
        waiters.forEach { $0() }
    }

    /// The remembered screen if it is still attached, else the main screen.
    private var currentScreen: NSScreen? {
        if let screen, NSScreen.screens.contains(screen) { return screen }
        return NSScreen.main
    }

    private func layout(animated: Bool) {
        guard let visible = currentScreen?.visibleFrame else { return }
        let frame = BarLayout.panelFrame(fittingSize: hostingView.fittingSize, visibleFrame: visible,
                                         placement: placement, margin: BarView.outerMargin)
        guard frame != targetFrame else { return }
        targetFrame = frame
        onFrameChange?()
        let animate = animated && panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Both paths go through the animator: a zero-duration change also replaces an animation
        // still in flight, which would otherwise keep moving the panel to its old frame.
        framesInFlight += 1
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = animate ? 0.25 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.framesInFlight = max(0, self.framesInFlight - 1)
                self.flushSettleWaitersIfIdle()
            }
        })
    }
}

extension FloatingBarController {
    /// The screen showing the target app's focused window, else `NSScreen.main`. Makes a synchronous
    /// AX call into the target app; if it may hang, read `AXDesktop.focusedWindowFrame(pid:)` off the
    /// main actor and pass the frame to `screen(forQuartzWindowFrame:)` instead.
    static func screen(forTargetPid pid: pid_t?) -> NSScreen? {
        guard let pid, let frame = AXDesktop.focusedWindowFrame(pid: pid) else { return NSScreen.main }
        return screen(forQuartzWindowFrame: frame)
    }

    /// The screen with the largest share of a window frame given in global Quartz coordinates
    /// (top-left origin, as AX reports it), else the one holding its center, else `NSScreen.main`.
    static func screen(forQuartzWindowFrame frame: CGRect) -> NSScreen? {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return NSScreen.main }
        let rect = BarLayout.appKitRect(fromQuartz: frame, primaryScreenHeight: primary.frame.height)
        guard let index = BarLayout.screenIndex(containing: rect, screenFrames: screens.map(\.frame)) else {
            return NSScreen.main
        }
        return screens[index]
    }
}

/// What the hosting view shows around the bar: which edge to pin it to, and who to tell when its
/// size changes.
@MainActor
private final class FloatingBarHostState: ObservableObject {
    @Published var alignment: Alignment = .bottom
    var onContentSizeChange: (() -> Void)?
}

/// Lays the bar out at its ideal size and pins it to the panel's anchored edge, so while the panel
/// frame animates the bar stays on its edge and the panel grows away from it.
private struct FloatingBarHost: View {
    @ObservedObject var state: FloatingBarHostState
    let content: AnyView

    var body: some View {
        content
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { _ in state.onContentSizeChange?() }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: state.alignment)
    }
}
#endif
