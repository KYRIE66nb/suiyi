import CoreGraphics
import XCTest

@testable import SuiYi

final class StateTests: XCTestCase {
    func testSwitchingConversationsRejectsStaleResultEvenAfterReturn() {
        var book = Notebook()
        let a = Conversation(client: "codex", window: "1", session: "a")
        let b = Conversation(client: "codex", window: "1", session: "b")
        book.open(a)
        book.current.draft.source = "只解释"
        let first = book.stamp
        book.open(b)
        XCTAssertEqual(book.current.draft.source, "")
        book.open(a)
        XCTAssertEqual(book.current.draft.source, "只解释")
        XCTAssertNotEqual(first, book.stamp)
        book.open(Conversation(client: "claude", window: "1", session: "a"))
        XCTAssertEqual(book.current.draft.style, .spoken)
        XCTAssertEqual(book.current.draft.source, "")
    }

    func testStreamingInvalidatesOldVersionAndDoesNotResendOnModelSwitch() {
        var book = Notebook()
        let first = book.receive(id: "msg", text: "The fix")
        XCTAssertNotNil(first)
        XCTAssertNil(book.receive(id: "msg", text: "The fix"))
        let second = book.receive(id: "msg", text: "The fix is ready.")
        XCTAssertEqual(book.current.rows.count, 1)
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(book.accepts(first!))
        XCTAssertTrue(book.accepts(second!))
        book.invalidate()
        XCTAssertFalse(book.accepts(second!))
        XCTAssertNil(book.receive(id: "msg", text: "The fix is ready."))
        XCTAssertNotNil(book.receive(id: "next", text: "Another update"))
        XCTAssertEqual(book.current.rows.count, 2)
    }

    func testManualEnglishLocksUntilExplicitRewrite() {
        var draft = Draft()
        draft.editSource("你", composing: true)
        XCTAssertFalse(draft.shouldTranslate)
        draft.editSource("Can you explain me?", composing: false)
        XCTAssertFalse(draft.shouldTranslate)
        draft.editSource("先别改 fix", composing: false)
        XCTAssertTrue(draft.shouldTranslate)
        draft.editEnglish("Do not change anything yet.")
        draft.editSource("只问一个问题", composing: false)
        XCTAssertFalse(draft.shouldTranslate)
        XCTAssertEqual(draft.english, "Do not change anything yet.")
        XCTAssertTrue(draft.locked)
        draft.install("Ask me one question.", note: nil)
        XCTAssertFalse(draft.locked)
        XCTAssertEqual(draft.english, "Ask me one question.")
    }

    func testOnlySendSelectedSentenceAsContext() {
        XCTAssertEqual(sentence(for: "fix", in: "First. The fix works! Last."), "The fix works!")
        XCTAssertEqual(sentence(for: "new text", in: "Wrong context."), "new text")
    }

    func testPanelDoesNotCoverTargetAndUsesSecondDisplayBeforeBall() {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let right = CGRect(x: 1440, y: 50, width: 1440, height: 850)
        let target = CGRect(x: 250, y: 40, width: 700, height: 830)
        let p = Placement.side(of: target, screens: [display])!
        XCTAssertGreaterThanOrEqual(p.minX, target.maxX)
        XCTAssertLessThanOrEqual(p.height, 675)
        XCTAssertNil(Placement.side(of: display, screens: [display]))
        XCTAssertTrue(right.contains(Placement.side(of: display, screens: [display, right])!))
        let left = Placement.side(of: CGRect(x: 600, y: 0, width: 840, height: 900), screens: [display])!
        XCTAssertLessThanOrEqual(left.maxX, 600)
    }
}
