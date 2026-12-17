import Foundation

/// Suspends the agent's confirm handler until the user answers the in-bar prompt or the
/// prompt is withdrawn. Platform-independent and thread-safe. Every prompt resolves exactly
/// once: the continuation is taken out under the lock and resumed outside it.
public final class ConfirmGate: @unchecked Sendable {
    /// Allow clicks are ignored for this long after the prompt opens. Deny is never delayed.
    public static let armingDelay: TimeInterval = 0.6

    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var currentId: String?
    private var openedAt: Date?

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
            openedAt = now()
            lock.unlock()
            previous?.resume(returning: false)
            onOpen()
        }
    }

    /// Returns false (and does nothing) if no prompt is open, or if approving within `armingDelay`.
    @discardableResult
    public func answer(_ approved: Bool) -> Bool {
        lock.lock()
        guard let cont = continuation, let opened = openedAt else {
            lock.unlock()
            return false
        }
        if approved && now().timeIntervalSince(opened) < Self.armingDelay {
            lock.unlock()
            return false
        }
        continuation = nil
        currentId = nil
        openedAt = nil
        lock.unlock()
        cont.resume(returning: approved)
        return true
    }

    /// Resolves an open prompt with `false`. No-op when none is open.
    public func withdraw() {
        lock.lock()
        let cont = continuation
        continuation = nil
        currentId = nil
        openedAt = nil
        lock.unlock()
        cont?.resume(returning: false)
    }

    public var openId: String? {
        lock.lock()
        defer { lock.unlock() }
        return currentId
    }
}
