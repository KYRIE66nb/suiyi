import Translation
import XCTest

@testable import SuiYi

final class ModelTests: XCTestCase {
    @MainActor func testManualReadWithoutProfileKeepsInputAvailable() async {
        let model = AppModel(defaults: nil)
        model.book.current.input = "I am offline."
        model.readInput()
        XCTAssertEqual(model.book.current.rows.last?.english, "I am offline.")
        XCTAssertFalse(model.busyWriting)
        XCTAssertNotNil(model.notice)
        XCTAssertNil(model.active)
    }

    @MainActor func testPauseAndSwitchInvalidatePendingWrites() async {
        let model = AppModel(defaults: nil)
        var profile = ModelProfile(name: "Local", baseURL: "http://localhost:1000", model: "model")
        model.prefs.profiles = [profile]
        model.activate(profile)
        model.prefs.autoDraft = true
        model.sourceChanged("测试", composing: true)
        XCTAssertFalse(model.busyWriting)
        model.sourceChanged("测试", composing: false)
        XCTAssertTrue(model.busyWriting)
        model.togglePause()
        XCTAssertFalse(model.busyWriting)
        model.togglePause()
        model.sourceChanged("只解释", composing: false)
        model.englishChanged("Explain only.")
        XCTAssertFalse(model.busyWriting)
        let stamp = model.book.stamp
        profile.id = UUID()
        model.prefs.profiles.append(profile)
        model.activate(profile)
        XCTAssertNotEqual(model.book.stamp, stamp)
        XCTAssertEqual(model.book.current.draft.english, "Explain only.")
        XCTAssertFalse(model.canFill)
    }

    @MainActor func testOnlyEnglishAndRestoredPlaceholdersCanBeCopied() async {
        let model = AppModel(defaults: nil)
        model.englishChanged("只解释，不运行。")
        XCTAssertFalse(model.canCopy)
        model.englishChanged("Please edit __SY_12ab_0__.")
        XCTAssertFalse(model.canCopy)
        model.englishChanged("Please edit src/file.ts.")
        XCTAssertTrue(model.canCopy)
    }

    func testModelEditOrNewDomainInvalidatesTestAndSecret() {
        var edit = ProfileEdit()
        edit.secret = "sample"
        edit.verified = true
        edit.updateURL("https://localhost/v1")
        XCTAssertTrue(edit.secret.isEmpty)
        XCTAssertFalse(edit.verified)
        edit.verified = true
        edit.profile.model = "other"
        XCTAssertFalse(edit.verified)
    }
}
