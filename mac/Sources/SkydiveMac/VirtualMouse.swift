// The agent's own pointer: clicks and scrolls that do not take the user's mouse.
// macOS only.
#if os(macOS)
import AppKit
import CoreGraphics
import Foundation

/// A window the window server reports at a point: owner, id and bounds (screen points,
/// top-left origin).
public struct WindowHit: Equatable, Sendable {
    public let pid: pid_t
    public let id: CGWindowID
    public let bounds: CGRect
}

/// Where the agent's pointer went, for the on-screen agent cursor.
public enum PointerEvent: Sendable, Equatable {
    case click(CGPoint)
    case scroll(CGPoint)
    /// The pointer moved there without clicking (hover, the end of a drag).
    case move(CGPoint)
}

/// How clicks and scrolls are delivered.
///
/// - `virtual` (default): events go to the target app's process (`CGEvent.postToPid`) with the
///   target window and a window-relative position, so the system cursor never moves and the
///   user keeps their mouse. Chromium web content (Chrome, Edge, Electron) drops such clicks
///   (scrolls work), so a click into web content is a real click whose cursor is put back where
///   the user had it straight away: the cursor visits the target for ~20 ms.
/// - `system`: the old behavior, real HID events that move the cursor and leave it there.
public enum PointerMode: String, Sendable {
    case virtual
    case system
}

enum VirtualMouse {
    /// `CGEventSetWindowLocation` (private, CoreGraphics): the window-relative position AppKit
    /// uses for a pid-targeted event once its window field is set; the event's screen location
    /// is then ignored. Nil if a future macOS drops the symbol: callers fall back to real events.
    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
    private static let setWindowLocation: SetWindowLocation? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else { return nil }
        return unsafeBitCast(sym, to: SetWindowLocation.self)
    }()

    /// The event field AppKit reads as `NSEvent.windowNumber` (undocumented, 51). The public
    /// "window under mouse pointer" fields are not used for routing.
    private static let windowNumberField = unsafeBitCast(UInt32(51), to: CGEventField.self)

    static var available: Bool { setWindowLocation != nil }

    /// Topmost window containing `p` (screen points, top-left origin), as a real click would hit
    /// it. Floating windows (layer > 0, like the HUD) count; the agent cursor overlay (screen-saver
    /// level, click-through) does not.
    static func topWindow(at p: CGPoint) -> WindowHit? {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list {
            guard let layer = w[kCGWindowLayer as String] as? Int, (0..<20).contains(layer),
                  let alpha = w[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.contains(p),
                  let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { continue }
            return WindowHit(pid: pid, id: id, bounds: r)
        }
        return nil
    }

    /// Tags `ev` as ours, aims it at `window` at screen point `p`, and posts it to the window's
    /// process only.
    private static func postToWindow(_ ev: CGEvent, at p: CGPoint, in window: WindowHit) {
        ev.setIntegerValueField(.eventSourceUserData, value: AXDesktop.syntheticEventTag)
        ev.setIntegerValueField(windowNumberField, value: Int64(window.id))
        ev.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.id))
        ev.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.id))
        ev.location = p
        setWindowLocation?(ev, CGPoint(x: p.x - window.bounds.minX, y: p.y - window.bounds.minY))
        ev.postToPid(window.pid)
    }

    /// A click delivered to `window`'s process only (left or right button, `count` 2 for a
    /// double click). The cursor does not move.
    @discardableResult
    static func click(at p: CGPoint, in window: WindowHit, button: CGMouseButton = .left, count: Int = 1) -> Bool {
        guard available else { return false }
        // A private source: the user's held modifier keys or buttons do not leak into the click.
        let src = CGEventSource(stateID: .privateState)
        let (down, up): (CGEventType, CGEventType) = button == .right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        var events: [(CGEventType, Int)] = [(.mouseMoved, 0)]
        for n in 1...max(1, count) { events += [(down, n), (up, n)] }
        for (type, n) in events {
            guard let ev = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return false }
            ev.flags = []
            if type != .mouseMoved { ev.setIntegerValueField(.mouseEventClickState, value: Int64(n)) }
            postToWindow(ev, at: p, in: window)
            usleep(type == down ? 10_000 : 5_000)
        }
        return true
    }

    /// The agent's pointer moves to `p` in `window` (a hover), without moving the cursor.
    @discardableResult
    static func move(to p: CGPoint, in window: WindowHit) -> Bool {
        guard available,
              let ev = CGEvent(mouseEventSource: CGEventSource(stateID: .privateState), mouseType: .mouseMoved,
                               mouseCursorPosition: p, mouseButton: .left) else { return false }
        ev.flags = []
        postToWindow(ev, at: p, in: window)
        return true
    }

    /// Press at `a`, move to `b` in small steps, release, all in `window`'s process.
    @discardableResult
    static func drag(from a: CGPoint, to b: CGPoint, in window: WindowHit) -> Bool {
        guard available else { return false }
        let src = CGEventSource(stateID: .privateState)
        var events: [(CGEventType, CGPoint)] = [(.mouseMoved, a), (.leftMouseDown, a)]
        events += dragPath(from: a, to: b).map { (.leftMouseDragged, $0) }
        events.append((.leftMouseUp, b))
        for (type, p) in events {
            guard let ev = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return false }
            ev.flags = []
            if type == .leftMouseDown || type == .leftMouseUp { ev.setIntegerValueField(.mouseEventClickState, value: 1) }
            postToWindow(ev, at: p, in: window)
            usleep(12_000)
        }
        return true
    }

    /// Intermediate points of a drag from `a` to `b`, ending at `b`: about one per 20 points,
    /// at least 4 and at most 30, so apps see a real movement.
    static func dragPath(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        let steps = min(30, max(4, Int(hypot(b.x - a.x, b.y - a.y) / 20)))
        return (1...steps).map { i in
            let t = CGFloat(i) / CGFloat(steps)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
    }

    /// Wheel scroll at `p` in `window`, without moving the cursor. Positive `dy` scrolls content
    /// down (towards the end), as in the protocol.
    @discardableResult
    static func scroll(dy: Int, at p: CGPoint, in window: WindowHit) -> Bool {
        guard available,
              let ev = CGEvent(scrollWheelEvent2Source: CGEventSource(stateID: .privateState), units: .line,
                               wheelCount: 1, wheel1: Int32(clamping: -dy), wheel2: 0, wheel3: 0) else { return false }
        ev.flags = []
        postToWindow(ev, at: p, in: window)
        return true
    }

    /// Whether the user is holding a mouse button right now (dragging, selecting): a click of
    /// ours in between would break their gesture.
    static var userButtonDown: Bool {
        [CGMouseButton.left, .right, .center].contains { CGEventSource.buttonState(.hidSystemState, button: $0) }
    }

    /// The cursor position as the user left it (screen points, top-left origin).
    static var cursorLocation: CGPoint? { CGEvent(source: nil)?.location }

    /// A real click at `p`, then the cursor goes back to where the user had it. For web content,
    /// which ignores pid-targeted clicks. The move back is tagged, so it is not a takeover.
    static func clickRestoringCursor(at p: CGPoint) {
        let saved = cursorLocation
        AXDesktop.click(at: p)
        if let saved, hypot(saved.x - p.x, saved.y - p.y) > 0.5 {
            usleep(5_000)
            AXDesktop.moveMouse(to: saved)
        }
    }
}
#endif
