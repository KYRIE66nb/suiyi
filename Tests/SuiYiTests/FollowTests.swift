import DesktopBridge
import Translation
import XCTest

@testable import SuiYi

final class FollowTests: XCTestCase {
    func window(_ id: String, pid: Int32 = 7) -> DesktopWindow {
        DesktopWindow(
            id: id, client: .codex, pid: pid, windowID: nil,
            frame: .zero, title: "Codex", isMinimized: false, isFocused: true)
    }
    func testSelectionCannotDriftToAnotherWindow() {
        let original = window("1")
        let neighbor = window("2")
        XCTAssertNil(WindowChoice.match([neighbor], prior: original, allowRestore: true))
        XCTAssertNil(WindowChoice.match([original, neighbor], prior: nil, allowRestore: true))
        XCTAssertNil(WindowChoice.match([original], prior: nil, allowRestore: false))
        XCTAssertEqual(WindowChoice.match([original, neighbor], prior: original, allowRestore: true), original)
        XCTAssertEqual(WindowChoice.match([neighbor], prior: window("3", pid: 42), allowRestore: true), neighbor)
    }

    @MainActor func testLeavingFollowedConversationStillConcealsContent() async {
        let model = AppModel(
            defaults: nil, foreground: { FrontApp(processIdentifier: 300, bundleIdentifier: "com.apple.finder") })
        var hidden = false
        model.hidePanel = { hidden = true }
        model.switchPage(Conversation(client: "codex", window: "1", session: "a"))
        model.book.current.draft.source = "Private draft"
        model.foregroundChanged()
        XCTAssertTrue(hidden)
        XCTAssertEqual(model.book.target, .manual)
        XCTAssertTrue(model.book.current.draft.source.isEmpty)
    }

    @MainActor func testPendingReadOnlyResumesBeforeSubmissionWithSameModel() async {
        let model = AppModel(defaults: nil)
        let first = ModelProfile()
        let second = ModelProfile()
        model.prefs.profiles = [first, second]
        model.activate(first)
        let target = Conversation(client: "codex", window: "1", session: "a")
        model.switchPage(target)
        model.receiveAuto(message: "x", text: "I changed one file.")
        XCTAssertEqual(model.translating.count, 1)
        model.switchPage(.manual)
        XCTAssertTrue(model.translating.isEmpty)
        model.switchPage(target)
        model.receiveAuto(message: "x", text: "I changed one file.")
        XCTAssertEqual(model.translating.count, 1)
        model.activate(second)
        model.receiveAuto(message: "x", text: "I changed one file.")
        XCTAssertTrue(model.translating.isEmpty)
    }
}
