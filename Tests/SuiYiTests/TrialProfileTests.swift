import Translation
import XCTest

@testable import SuiYi

final class TrialProfileTests: XCTestCase {
    @MainActor func testTrialSetupDoesNotCopyTheActiveCredentialOrReplaceAnExistingService() async throws {
        let original = ModelProfile()
        let model = AppModel(defaults: nil)
        model.prefs.profiles = [original]
        model.activate(original)
        XCTAssertThrowsError(try model.saveCodingTrial(secret: ""))
        XCTAssertEqual(model.active, original)
        XCTAssertEqual(model.prefs.profiles, [original])
        XCTAssertThrowsError(try model.saveCodingTrial(secret: "invalid\nheader"))
        XCTAssertEqual(model.active, original)
    }

    func testTrialProfilePreservesTheAPIPathButNeverEncodesItsKey() throws {
        let edit = ProfileEdit(profile: .codingPlan, secret: "synthetic-user-secret")
        let trial = try edit.preparedForSave(testOnly: true, existing: [])
        XCTAssertEqual(
            try trial.endpoint().absoluteString, "https://open.bigmodel.cn/api/coding/paas/v4/chat/completions")
        XCTAssertEqual(trial.model, "glm-5.3-flash")
        XCTAssertTrue(trial.isTestOnly)
        var prefs = Preferences()
        prefs.profiles = [trial]
        prefs.activeID = trial.id
        let data = try JSONEncoder().encode(prefs)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(edit.secret))
        let restored = try JSONDecoder().decode(Preferences.self, from: data)
        XCTAssertEqual(restored.profiles.first?.isTestOnly, true)
        XCTAssertEqual(restored.activeID, trial.id)
        XCTAssertThrowsError(try edit.preparedForSave(testOnly: false, existing: [trial]))
    }

    func testTrialCannotOverwriteValidatedCredentialsAndPromotionNeedsAValidTest() throws {
        let original = ModelProfile()
        var edit = ProfileEdit(profile: original, secret: "synthetic")
        let copy = try edit.preparedForSave(testOnly: true, existing: [original])
        XCTAssertNotEqual(original.id, copy.id)
        XCTAssertTrue(copy.isTestOnly)
        edit.profile = copy
        let again = try edit.preparedForSave(testOnly: true, existing: [original, copy])
        XCTAssertEqual(again.id, copy.id)
        XCTAssertThrowsError(try edit.preparedForSave(testOnly: false, existing: [original, copy]))
        edit.verified = true
        let verified = try edit.preparedForSave(testOnly: false, existing: [original, copy])
        XCTAssertFalse(verified.isTestOnly)
        XCTAssertEqual(verified.id, copy.id)
        edit.updateURL("http://open.bigmodel.cn/api/coding/paas/v4")
        XCTAssertThrowsError(try edit.preparedForSave(testOnly: true, existing: [original, copy]))
    }

    @MainActor func testLegacyConfigurationRemainsVerifiedWhileManualTrialBlocksFollowing() async throws {
        let legacy = Data(
            #"{"id":"ED1C1950-831A-4556-BD83-62EEA305D19A","name":"local","baseURL":"http://localhost:7788/v1","model":"test","revision":1}"#
                .utf8)
        let old = try JSONDecoder().decode(ModelProfile.self, from: legacy)
        XCTAssertFalse(old.isTestOnly)
        let model = AppModel(
            defaults: nil, foreground: { FrontApp(processIdentifier: 23, bundleIdentifier: "com.openai.codex") })
        let trial = try ProfileEdit(profile: .codingPlan, secret: "synthetic").preparedForSave(
            testOnly: true, existing: [old])
        model.prefs.profiles = [old, trial]
        model.prefs.clients.insert(.codex)
        model.prefs.approved.insert(.codex)
        model.activate(old)
        XCTAssertTrue(model.canAutoRead)
        model.activate(trial)
        XCTAssertFalse(model.canAutoRead)
        XCTAssertNil(model.check("Some reply", automatic: true))
        XCTAssertNil(model.check("password=sample-secret"))
        XCTAssertEqual(model.check("I need a hint."), trial)
        model.activate(old)
        XCTAssertTrue(model.canAutoRead)
    }
}
