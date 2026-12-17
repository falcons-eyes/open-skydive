import Foundation

/// Suspends the agent's confirm handler until the user answers the in-bar prompt or the
/// prompt is withdrawn. Platform-independent and thread-safe. Every prompt resolves exactly
/// once: the continuation is taken out under the lock and resumed outside it.
///
/// Allow is armed only once the host reports the prompt on screen (`markShown`) and
/// `armingDelay` has passed since then, so a click already on its way when the bar appears or
/// moves cannot approve. Deny always works.
public final class ConfirmGate: @unchecked Sendable {
    /// Allow clicks are ignored for this long after the prompt is shown. Deny is never delayed.
    public static let armingDelay: TimeInterval = 0.6

    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var currentId: String?
    /// When the open prompt was last reported on screen; nil until `markShown`.
    private var shownAt: Date?

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    /// Suspends until answered or withdrawn. `onOpen` runs synchronously when the prompt opens,
    /// after `openId` is set. A prompt already open is resolved with `false` first.
    public func ask(id: String, onOpen: @Sendable () -> Void) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            lock.lock()
            let previous = continuation
            continuation = cont
            currentId = id
            shownAt = nil
            lock.unlock()
            previous?.resume(returning: false)
            onOpen()
        }
    }

    /// The prompt `id` is on screen and settled: (re)starts its arming clock. No-op unless `id`
    /// is the open prompt.
    public func markShown(id: String) {
        lock.lock()
        if currentId == id { shownAt = now() }
        lock.unlock()
    }

    /// The prompt `id` moved or resized on screen: disarms Allow until `markShown` is called
    /// again. No-op unless `id` is the open prompt.
    public func markMoved(id: String) {
        lock.lock()
        if currentId == id { shownAt = nil }
        lock.unlock()
    }

    /// Answers whatever prompt is open. Returns false (and does nothing) if none is open, or if
    /// approving before it was shown or within `armingDelay` of being shown.
    @discardableResult
    public func answer(_ approved: Bool) -> Bool {
        resolve(id: nil, approved: approved)
    }

    /// Answers the prompt `id`. Like `answer(_:)`, but a no-op unless `id` is the open prompt;
    /// the check and the answer happen under one lock.
    @discardableResult
    public func answer(id: String, _ approved: Bool) -> Bool {
        resolve(id: id, approved: approved)
    }

    /// Resolves whatever prompt is open with `false`. No-op when none is open.
    public func withdraw() {
        take(id: nil)?.resume(returning: false)
    }

    /// Resolves the prompt `id` with `false`. No-op unless `id` is the open prompt.
    public func withdraw(id: String) {
        take(id: id)?.resume(returning: false)
    }

    public var openId: String? {
        lock.lock()
        defer { lock.unlock() }
        return currentId
    }

    private func resolve(id: String?, approved: Bool) -> Bool {
        lock.lock()
        guard continuation != nil, id == nil || id == currentId else {
            lock.unlock()
            return false
        }
        if approved {
            guard let shown = shownAt, now().timeIntervalSince(shown) >= Self.armingDelay else {
                lock.unlock()
                return false
            }
        }
        let cont = takeLocked()
        lock.unlock()
        cont?.resume(returning: approved)
        return true
    }

    /// Takes the open continuation (when `id` is nil or matches), clearing the prompt.
    private func take(id: String?) -> CheckedContinuation<Bool, Never>? {
        lock.lock()
        defer { lock.unlock() }
        guard id == nil || id == currentId else { return nil }
        return takeLocked()
    }

    private func takeLocked() -> CheckedContinuation<Bool, Never>? {
        let cont = continuation
        continuation = nil
        currentId = nil
        shownAt = nil
        return cont
    }
}
