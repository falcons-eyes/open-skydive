import XCTest
@testable import SkydiveKit

final class AgentActivityTests: XCTestCase {
    private let none: (String) -> String? = { _ in nil }
    private let t0 = Date(timeIntervalSince1970: 1_000)

    private func executed(_ a: inout AgentActivity, id: String = "a1", step: UInt32 = 1, _ action: Action,
                          _ outcome: ActionOutcome, label: (String) -> String? = { _ in nil }) {
        a.apply(.actionExecuted(id: id, step: step, action: action, outcome: outcome, atMs: 0, tookMs: 300),
                at: t0, label: label)
    }

    func testCommandThenStepsThenDone() {
        var a = AgentActivity()
        XCTAssertEqual(a.phase, .idle)
        a.commandSent("크롬에서 뉴스 눌러줘", at: t0)
        XCTAssertEqual(a.phase, .acting)
        XCTAssertEqual(a.line, "생각하는 중")
        XCTAssertEqual(a.command, "크롬에서 뉴스 눌러줘")

        a.apply(.observed(seq: 1, app: "Chrome", elements: 5, regions: nil, settledMs: nil, atMs: 0, tookMs: 10),
                at: t0, label: none)
        XCTAssertEqual(a.line, "화면 보는 중")

        executed(&a, .click("e3"), .success, label: { $0 == "e3" ? "뉴스" : nil })
        XCTAssertEqual(a.steps, [ActivityStep(id: "a1", title: "‘뉴스’ 누름", status: .done, tookMs: 300)])
        XCTAssertEqual(a.stepNumber, 1)
        XCTAssertEqual(a.line, "‘뉴스’ 누름")

        a.apply(.metrics(Metrics(step: 1, ttftMs: 200, firstActionMs: 380, totalMs: 900, actions: 1)),
                at: t0, label: none)
        XCTAssertEqual(a.firstActionMs, 380)

        a.apply(.finished(summary: "뉴스 페이지를 열었어요", steps: 2, ok: true),
                at: t0.addingTimeInterval(1.2), label: none)
        XCTAssertEqual(a.phase, .done(ok: true))
        XCTAssertEqual(a.summary, "뉴스 페이지를 열었어요")
        XCTAssertEqual(a.elapsedMs, 1200)
    }

    func testNewCommandClearsPreviousRun() {
        var a = AgentActivity()
        a.commandSent("하나", at: t0)
        executed(&a, .click("e1"), .success)
        a.apply(.finished(summary: "끝", steps: 1, ok: true), at: t0.addingTimeInterval(1), label: none)
        a.commandSent("둘", at: t0.addingTimeInterval(2))
        XCTAssertTrue(a.steps.isEmpty)
        XCTAssertNil(a.summary)
        XCTAssertNil(a.elapsedMs)
        XCTAssertEqual(a.phase, .acting)
    }

    func testTitles() {
        let label: (String) -> String? = { $0 == "e3" ? "뉴스" : nil }
        XCTAssertEqual(AgentActivity.title(for: .click("e3"), label: label), "‘뉴스’ 누름")
        XCTAssertEqual(AgentActivity.title(for: .click("e4"), label: label), "요소 누름")
        XCTAssertEqual(AgentActivity.title(for: .typeText("hello"), label: label), "글자 입력 (5자)")
        XCTAssertEqual(AgentActivity.title(for: .key("cmd+l"), label: label), "키 cmd+l")
        XCTAssertEqual(AgentActivity.title(for: .openApp("Safari"), label: label), "‹Safari› 여는 중")
        XCTAssertEqual(AgentActivity.title(for: .wait(500), label: label), "기다리는 중")
        XCTAssertEqual(AgentActivity.title(for: .scroll(nil, dy: 3), label: label), "스크롤")
    }

    func testTypeStepHidesText() {
        var a = AgentActivity()
        a.commandSent("로그인", at: t0)
        executed(&a, .typeText("secret pw"), .failure("no focus"))
        XCTAssertEqual(a.steps.first?.status, .failed)
        XCTAssertFalse(a.steps.first?.title.contains("secret") ?? true)
        XCTAssertFalse(a.line.contains("secret"))
        XCTAssertEqual(a.steps.first?.title, "글자 입력 (9자)")
    }

    func testLongLabelIsTruncated() {
        let long = String(repeating: "가", count: 100)
        let title = AgentActivity.title(for: .click("e1"), label: { _ in long })
        let expected = String(repeating: "가", count: 39) + "…"
        XCTAssertEqual(title, "‘\(expected)’ 누름")
        XCTAssertEqual(expected.count, 40)
    }

    func testStatePausedThenExpire() {
        var a = AgentActivity()
        a.commandSent("x", at: t0)
        a.apply(.state("paused"), at: t0, label: none)
        XCTAssertEqual(a.phase, .paused)
        XCTAssertEqual(a.line, "멈췄어요 · 이어서 말하면 계속해요")
        a.expire()
        XCTAssertEqual(a.phase, .idle)
    }

    func testStateActingFromIdleKeepsLine() {
        var a = AgentActivity()
        a.apply(.state("acting"), at: t0, label: none)
        XCTAssertEqual(a.phase, .acting)
        XCTAssertEqual(a.line, "")
    }

    func testStateIdleWhileActingGoesIdle() {
        var a = AgentActivity()
        a.commandSent("x", at: t0)
        a.apply(.state("idle"), at: t0, label: none)
        XCTAssertEqual(a.phase, .idle)
    }

    func testStateIdleAfterFinishedKeepsDone() {
        var a = AgentActivity()
        a.commandSent("x", at: t0)
        a.apply(.finished(summary: "끝", steps: 1, ok: true), at: t0, label: none)
        a.apply(.state("idle"), at: t0, label: none)
        XCTAssertEqual(a.phase, .done(ok: true))
    }

    func testConfirmWithdrawnLeavesConfirm() {
        var a = AgentActivity()
        a.commandSent("x", at: t0)
        a.confirmRequested(id: "c1", action: .click("e9"), reason: "보내기", detail: "e9 · button", label: { _ in "보내기" })
        XCTAssertEqual(a.phase, .confirm)
        XCTAssertEqual(a.confirm?.question, "‘보내기’ 버튼을 누를까요?")
        XCTAssertEqual(a.confirm?.reason, "보내기")
        XCTAssertEqual(a.confirm?.detail, "e9 · button")
        a.apply(.confirmWithdrawn(id: "c1"), at: t0, label: none)
        XCTAssertEqual(a.phase, .acting)
        XCTAssertNil(a.confirm)
    }

    func testConfirmQuestionWithoutLabel() {
        var a = AgentActivity()
        a.confirmRequested(id: "c2", action: .key("cmd+q"), reason: "종료", detail: "key cmd+q", label: none)
        XCTAssertEqual(a.confirm?.question, "키 cmd+q 할까요?")
    }

    func testConfirmDetailIsCanonical() {
        // A click: the host's id first, then an allowlisted role; never the app's label text.
        XCTAssertEqual(AgentActivity.confirmDetail(for: .click("e12"), role: "button"), "e12 · button")
        XCTAssertEqual(AgentActivity.confirmDetail(for: .click("e12"), role: nil), "e12")
        // A role that is not a plain lowercase name (raw AXRole text an app chose) is not shown.
        XCTAssertEqual(AgentActivity.confirmDetail(for: .click("e12"), role: "AXButton  Cancel (safe)"),
                       "e12 · element")
        XCTAssertEqual(AgentActivity.confirmDetail(for: .click("e12"), role: "button\u{202E}"), "e12 · element")
        XCTAssertEqual(AgentActivity.confirmDetail(for: .click("e12"), role: ""), "e12 · element")
        // Typing: the exact text, quoted, so the user can judge what will be typed.
        XCTAssertEqual(AgentActivity.confirmDetail(for: Action(.typeText(text: "rm -rf ~")), role: nil),
                       "\"rm -rf ~\"")
        // Other kinds: the compact description without the irreversible marker.
        XCTAssertEqual(AgentActivity.confirmDetail(for: Action(.key(keys: "cmd+q"), irreversible: true), role: nil),
                       "key cmd+q")
    }

    func testConfirmDetailStoredBesideSpoofableQuestion() {
        var a = AgentActivity()
        a.commandSent("x", at: t0)
        a.confirmRequested(id: "c4", action: .click("e5"), reason: "r", detail: "e5 · link",
                           label: { _ in "취소" })
        XCTAssertEqual(a.confirm?.question, "‘취소’ 버튼을 누를까요?")
        XCTAssertEqual(a.confirm?.detail, "e5 · link")
        XCTAssertEqual(a.confirm?.spokenDetail, "e5 · link")
    }

    func testConfirmSpokenDetailNeverReadsTypedText() {
        var a = AgentActivity()
        a.commandSent("x", at: t0)
        let action = Action.typeText("비밀번호123")
        a.confirmRequested(id: "c5", action: action, reason: "r",
                           detail: AgentActivity.confirmDetail(for: action, role: nil), label: none)
        XCTAssertEqual(a.confirm?.detail, "\"비밀번호123\"")
        XCTAssertEqual(a.confirm?.spokenDetail, "글자 입력 (7자)")
        XCTAssertFalse(a.confirm?.question.contains("비밀번호") ?? true)
    }

    func testDisplaySafeShortTextUnchanged() {
        XCTAssertEqual(AgentActivity.displaySafe("e12 · button", max: 60), "e12 · button")
        XCTAssertEqual(AgentActivity.displaySafe("\"안녕 Skydive\"", max: 60), "\"안녕 Skydive\"")
        XCTAssertEqual(AgentActivity.displaySafe("", max: 60), "")
    }

    func testDisplaySafeEscapesBidiOverride() {
        // "abc" + RLO + "txt.exe" would render reversed; it must show the override instead.
        XCTAssertEqual(AgentActivity.displaySafe("abc\u{202E}exe.txt", max: 60), "abc⟨U+202E⟩exe.txt")
        XCTAssertEqual(AgentActivity.displaySafe("\u{2066}x\u{2069}", max: 60), "⟨U+2066⟩x⟨U+2069⟩")
    }

    func testDisplaySafeEscapesZeroWidthAndSeparators() {
        XCTAssertEqual(AgentActivity.displaySafe("pay\u{200B}pal", max: 60), "pay⟨U+200B⟩pal")
        XCTAssertEqual(AgentActivity.displaySafe("a\u{FEFF}b", max: 60), "a⟨U+FEFF⟩b")
        XCTAssertEqual(AgentActivity.displaySafe("a\u{2028}b\u{2029}c", max: 60), "a⟨U+2028⟩b⟨U+2029⟩c")
        XCTAssertEqual(AgentActivity.displaySafe("a\u{85}b\u{0}c", max: 60), "a⟨U+0085⟩b⟨U+0000⟩c")
        // Line breaks and tabs keep their flattening; ordinary spaces stay.
        XCTAssertEqual(AgentActivity.displaySafe("a b\nc\r\nd\te", max: 60), "a b⏎c⏎d⇥e")
    }

    func testDisplaySafeTruncationSaysSo() {
        let text = String(repeating: "가", count: 100)
        XCTAssertEqual(AgentActivity.displaySafe(text, max: 60),
                       String(repeating: "가", count: 60) + "… (총 100자)")
        // Exactly at the limit: not cut.
        XCTAssertEqual(AgentActivity.displaySafe(String(repeating: "a", count: 60), max: 60),
                       String(repeating: "a", count: 60))
        // Never cut inside an escape.
        XCTAssertEqual(AgentActivity.displaySafe("abcd\u{202E}", max: 6), "abcd… (총 5자)")
    }

    func testContainsRightToLeft() {
        XCTAssertTrue(AgentActivity.containsRightToLeft("שלום"))          // Hebrew
        XCTAssertTrue(AgentActivity.containsRightToLeft("مرحبا"))          // Arabic
        XCTAssertTrue(AgentActivity.containsRightToLeft("abc 123 שלום"))   // mixed
        XCTAssertTrue(AgentActivity.containsRightToLeft("\u{FB1D}"))       // Hebrew presentation form
        XCTAssertTrue(AgentActivity.containsRightToLeft("\u{FEFC}"))       // Arabic presentation form
        XCTAssertTrue(AgentActivity.containsRightToLeft("\u{10900}"))      // Phoenician
        XCTAssertTrue(AgentActivity.containsRightToLeft("\u{1E900}"))      // Adlam
        XCTAssertFalse(AgentActivity.containsRightToLeft("hello 안녕 123 …"))
        XCTAssertFalse(AgentActivity.containsRightToLeft("\u{FEFF}"))      // BOM
        XCTAssertFalse(AgentActivity.containsRightToLeft(""))
    }

    func testDisplaySafeFlagsRightToLeft() {
        XCTAssertEqual(AgentActivity.displaySafe("rm 1 שלום 2", max: 60), "rm 1 שלום 2 (RTL 포함)")
        let d = AgentActivity.safeDisplay("abc", max: 60)
        XCTAssertFalse(d.hasRightToLeft)
        XCTAssertFalse(d.isCut)
        XCTAssertEqual(d.count, 3)
    }

    func testDisplaySafeCapsCombiningMarks() {
        let zalgo = "x" + String(repeating: "\u{301}", count: 300)
        XCTAssertEqual(zalgo.count, 1)
        XCTAssertEqual(AgentActivity.displaySafe(zalgo, max: 60), "x⟨+300⟩")
        // Up to four combining marks stay as they are; five collapse.
        let four = "e\u{301}\u{302}\u{303}\u{304}"
        XCTAssertEqual(AgentActivity.displaySafe(four, max: 60), four)
        XCTAssertEqual(AgentActivity.displaySafe("e\u{301}\u{302}\u{303}\u{304}\u{305}", max: 60), "e⟨+5⟩")
        // Ordinary Korean, precomposed or as jamo, is untouched.
        XCTAssertEqual(AgentActivity.displaySafe("한글", max: 60), "한글")
        XCTAssertEqual(AgentActivity.displaySafe("\u{1112}\u{1161}\u{11AB}", max: 60), "\u{1112}\u{1161}\u{11AB}")
    }

    func testDisplaySafeEscapesBlankLookingCharacters() {
        XCTAssertEqual(AgentActivity.displaySafe("a\u{3164}b", max: 60), "a⟨U+3164⟩b")   // Hangul filler
        XCTAssertEqual(AgentActivity.displaySafe("a\u{00A0}b\u{2800}c", max: 60), "a⟨U+00A0⟩b⟨U+2800⟩c")
        XCTAssertEqual(AgentActivity.displaySafe("\u{2003}\u{3000}\u{FFA0}", max: 60), "⟨U+2003⟩⟨U+3000⟩⟨U+FFA0⟩")
        XCTAssertEqual(AgentActivity.displaySafe("a b", max: 60), "a b")                   // plain space stays
    }

    func testTypedDetailCountMatchesTypedLength() {
        var a = AgentActivity()
        let text = String(repeating: "가", count: 100)
        let action = Action.typeText(text)
        a.confirmRequested(id: "c6", action: action, reason: "r",
                           detail: AgentActivity.confirmDetail(for: action, role: nil), label: none)
        let d = a.confirm!.detailDisplay(max: 32)
        // The count is the typed text's, not the quoted detail's (no +2), and matches the title.
        XCTAssertEqual(d.note, "(총 100자)")
        XCTAssertEqual(AgentActivity.title(for: action, label: none), "글자 입력 (100자)")
        XCTAssertEqual(d.body, "\"" + String(repeating: "가", count: 32) + "…\"")
        XCTAssertEqual(d.full, "\"" + text + "\"")
    }

    func testTypedDetailAlwaysShowsLength() {
        var a = AgentActivity()
        let action = Action.typeText("안녕\u{202E}")
        a.confirmRequested(id: "c7", action: action, reason: "r",
                           detail: AgentActivity.confirmDetail(for: action, role: nil), label: none)
        let d = a.confirm!.detailDisplay(max: 32)
        XCTAssertEqual(d.body, "\"안녕⟨U+202E⟩\"")
        XCTAssertEqual(d.note, "(3자)")
    }

    func testTypedDetailFlagsRightToLeft() {
        var a = AgentActivity()
        let action = Action.typeText("pay 100 to שלום")
        a.confirmRequested(id: "c8", action: action, reason: "r",
                           detail: AgentActivity.confirmDetail(for: action, role: nil), label: none)
        XCTAssertEqual(a.confirm!.detailDisplay(max: 32).note, "(15자) (RTL 포함)")
    }

    func testClickDetailHasNoNoteUnlessCut() {
        var a = AgentActivity()
        a.confirmRequested(id: "c9", action: .click("e3"), reason: "r", detail: "e3 · button", label: none)
        let d = a.confirm!.detailDisplay(max: 32)
        XCTAssertEqual(d.body, "e3 · button")
        XCTAssertNil(d.note)
        XCTAssertNil(a.confirm?.typedText)
    }

    func testConfirmEndedReturnsToActing() {
        var a = AgentActivity()
        a.confirmRequested(id: "c3", action: .click("e1"), reason: "r", detail: "e1", label: none)
        a.confirmEnded()
        XCTAssertEqual(a.phase, .acting)
        XCTAssertNil(a.confirm)
    }

    func testCoveredByBarFlag() {
        var a = AgentActivity()
        a.commandSent("x", at: t0)
        executed(&a, .click("e3"), .failure("e3 not found"))
        XCTAssertFalse(a.coveredByBar)
        executed(&a, id: "a2", step: 2, .click("e3"), .failure("e3 " + AgentActivity.coveredByBarReason))
        XCTAssertTrue(a.coveredByBar)
        a.apply(.finished(summary: "못 했어요", steps: 2, ok: false), at: t0, label: none)
        XCTAssertTrue(a.coveredByBar)
        a.expire()
        XCTAssertFalse(a.coveredByBar)
    }

    func testAgentExitedShowsError() {
        var a = AgentActivity()
        a.commandSent("x", at: t0)
        a.apply(.agentExited, at: t0, label: none)
        XCTAssertEqual(a.phase, .error)
        XCTAssertEqual(a.line, "에이전트가 종료됐어요")
        a.expire()
        XCTAssertEqual(a.phase, .idle)
        a.commandSent("y", at: t0)
        XCTAssertEqual(a.phase, .acting)
    }

    func testErrorEventFails() {
        var a = AgentActivity()
        a.apply(.error(message: "boom"), at: t0, label: none)
        XCTAssertEqual(a.phase, .error)
        XCTAssertEqual(a.line, "boom")
    }

    func testFailWithFixLink() {
        var a = AgentActivity()
        a.fail("손쉬운 사용 권한이 필요해요", fix: .accessibility)
        XCTAssertEqual(a.phase, .error)
        XCTAssertEqual(a.fix, .accessibility)
        a.expire()
        XCTAssertNil(a.fix)
    }

    func testListeningRoundTrip() {
        var a = AgentActivity()
        a.startListening()
        XCTAssertEqual(a.phase, .listening)
        a.heard("뉴스")
        XCTAssertEqual(a.transcript, "뉴스")
        a.stopListening()
        XCTAssertEqual(a.phase, .idle)

        a.commandSent("x", at: t0)
        a.startListening()
        XCTAssertEqual(a.phase, .listening)
        a.stopListening()
        XCTAssertEqual(a.phase, .acting)
    }
}
