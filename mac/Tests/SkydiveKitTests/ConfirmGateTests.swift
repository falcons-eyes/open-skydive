import XCTest
@testable import SkydiveKit

private final class GateClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000)
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return current }
    func advance(_ seconds: TimeInterval) { lock.lock(); current += seconds; lock.unlock() }
}

final class ConfirmGateTests: XCTestCase {
    private func makeGate() -> (ConfirmGate, GateClock) {
        let clock = GateClock()
        return (ConfirmGate(now: { clock.now() }), clock)
    }

    /// Starts `ask` in a task and waits (bounded) until the prompt is open.
    private func startAsk(_ gate: ConfirmGate, id: String) async -> Task<Bool, Never> {
        let task = Task { await gate.ask(id: id, onOpen: {}) }
        for _ in 0..<2000 where gate.openId != id {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(gate.openId, id)
        return task
    }

    func testDenyResolvesFalse() async {
        let (gate, _) = makeGate()
        let task = await startAsk(gate, id: "a")
        XCTAssertTrue(gate.answer(false))
        let result = await task.value
        XCTAssertFalse(result)
        XCTAssertNil(gate.openId)
    }

    func testAllowAfterArmingResolvesTrue() async {
        let (gate, clock) = makeGate()
        let task = await startAsk(gate, id: "a")
        gate.markShown(id: "a")
        clock.advance(0.7)
        XCTAssertTrue(gate.answer(true))
        let result = await task.value
        XCTAssertTrue(result)
    }

    func testAllowDuringArmingIsIgnored() async {
        let (gate, clock) = makeGate()
        let task = await startAsk(gate, id: "a")
        gate.markShown(id: "a")
        clock.advance(0.3)
        XCTAssertFalse(gate.answer(true))
        XCTAssertEqual(gate.openId, "a")
        XCTAssertTrue(gate.answer(false))
        let result = await task.value
        XCTAssertFalse(result)
    }

    func testWithdrawResolvesFalse() async {
        let (gate, _) = makeGate()
        let task = await startAsk(gate, id: "a")
        gate.withdraw()
        let result = await task.value
        XCTAssertFalse(result)
        XCTAssertNil(gate.openId)
    }

    func testWithdrawThenAnswerIsNoOp() async {
        let (gate, clock) = makeGate()
        let task = await startAsk(gate, id: "a")
        gate.withdraw()
        clock.advance(1)
        XCTAssertFalse(gate.answer(true))
        XCTAssertFalse(gate.answer(false))
        let result = await task.value
        XCTAssertFalse(result)
    }

    func testOpenIdTracksPrompt() async {
        let (gate, _) = makeGate()
        XCTAssertNil(gate.openId)
        let task = await startAsk(gate, id: "x1")
        XCTAssertEqual(gate.openId, "x1")
        gate.answer(false)
        _ = await task.value
        XCTAssertNil(gate.openId)
    }

    func testOnOpenRunsSynchronouslyWithOpenIdSet() async {
        let (gate, _) = makeGate()
        let seen = Box<String?>(nil)
        let task = Task { await gate.ask(id: "o", onOpen: { seen.set(gate.openId) }) }
        for _ in 0..<2000 where gate.openId == nil { try? await Task.sleep(nanoseconds: 1_000_000) }
        gate.answer(false)
        _ = await task.value
        XCTAssertEqual(seen.get(), "o")
    }

    func testSecondAskWithdrawsFirst() async {
        let (gate, _) = makeGate()
        let first = await startAsk(gate, id: "one")
        let second = await startAsk(gate, id: "two")
        let firstResult = await first.value
        XCTAssertFalse(firstResult)
        XCTAssertEqual(gate.openId, "two")
        XCTAssertTrue(gate.answer(false))
        let secondResult = await second.value
        XCTAssertFalse(secondResult)
    }

    func testWithdrawWithOtherIdIsNoOp() async {
        let (gate, _) = makeGate()
        let task = await startAsk(gate, id: "b")
        gate.withdraw(id: "a")
        XCTAssertEqual(gate.openId, "b")
        gate.withdraw(id: "b")
        XCTAssertNil(gate.openId)
        let result = await task.value
        XCTAssertFalse(result)
    }

    func testAnswerWithStaleIdIsNoOp() async {
        let (gate, clock) = makeGate()
        let task = await startAsk(gate, id: "b")
        gate.markShown(id: "b")
        clock.advance(1)
        XCTAssertFalse(gate.answer(id: "a", true))
        XCTAssertFalse(gate.answer(id: "a", false))
        XCTAssertEqual(gate.openId, "b")
        XCTAssertTrue(gate.answer(id: "b", true))
        let result = await task.value
        XCTAssertTrue(result)
    }

    func testAllowRefusedBeforeMarkShown() async {
        let (gate, clock) = makeGate()
        let task = await startAsk(gate, id: "a")
        clock.advance(5)
        XCTAssertFalse(gate.answer(true))
        XCTAssertFalse(gate.answer(id: "a", true))
        // Shown for another prompt id: still not armed.
        gate.markShown(id: "other")
        clock.advance(5)
        XCTAssertFalse(gate.answer(id: "a", true))
        XCTAssertEqual(gate.openId, "a")
        // Deny works without markShown.
        XCTAssertTrue(gate.answer(id: "a", false))
        let result = await task.value
        XCTAssertFalse(result)
    }

    func testArmingCountsFromMarkShown() async {
        let (gate, clock) = makeGate()
        let task = await startAsk(gate, id: "a")
        clock.advance(2)
        gate.markShown(id: "a")
        clock.advance(0.5)
        XCTAssertFalse(gate.answer(id: "a", true))
        // Shown again (the bar moved): the clock restarts.
        gate.markShown(id: "a")
        clock.advance(0.5)
        XCTAssertFalse(gate.answer(id: "a", true))
        clock.advance(0.2)
        XCTAssertTrue(gate.answer(id: "a", true))
        let result = await task.value
        XCTAssertTrue(result)
    }

    func testMarkMovedDisarmsUntilShownAgain() async {
        let (gate, clock) = makeGate()
        let task = await startAsk(gate, id: "a")
        gate.markShown(id: "a")
        clock.advance(1)
        // Moving another prompt's id changes nothing.
        gate.markMoved(id: "other")
        // The panel moved: armed no longer, however long ago it was shown.
        gate.markMoved(id: "a")
        clock.advance(5)
        XCTAssertFalse(gate.answer(id: "a", true))
        // Shown again after the move: the arming delay counts from there.
        gate.markShown(id: "a")
        clock.advance(0.3)
        XCTAssertFalse(gate.answer(id: "a", true))
        clock.advance(0.4)
        XCTAssertTrue(gate.answer(id: "a", true))
        let result = await task.value
        XCTAssertTrue(result)
    }

    func testMarkMovedWithOtherIdKeepsArming() async {
        let (gate, clock) = makeGate()
        let task = await startAsk(gate, id: "a")
        gate.markShown(id: "a")
        clock.advance(1)
        gate.markMoved(id: "b")
        XCTAssertTrue(gate.answer(id: "a", true))
        _ = await task.value
    }

    func testNewPromptNeedsItsOwnMarkShown() async {
        let (gate, clock) = makeGate()
        let first = await startAsk(gate, id: "one")
        gate.markShown(id: "one")
        let second = await startAsk(gate, id: "two")
        _ = await first.value
        clock.advance(1)
        XCTAssertFalse(gate.answer(true))
        gate.withdraw()
        _ = await second.value
    }
}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
}
