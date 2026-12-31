import XCTest

@testable import Translation

final class SegmentTests: XCTestCase {
    func testMarkersRoundTripAndRejectAnyMismatch() {
        let texts = ["Run the tests.", "先不要改代码。"]
        XCTAssertEqual(Segments.join(texts), "[[1]] Run the tests.\n[[2]] 先不要改代码。")
        XCTAssertEqual(
            Segments.split("[[1]] 运行测试。\n\n[[2]]\nDo not change code.", count: 2), ["运行测试。", "Do not change code."])
        for bad in [
            "[[1]] 运行测试。", "[[2]] A\n[[1]] B", "[[1]] A\n[[1]] B", "[[1]] A\n[[2]] ", "[[1]] A\n[[2]] B\n[[3]] C",
        ] {
            XCTAssertNil(Segments.split(bad, count: 2), bad)
        }
    }

    func testMainLanguageIgnoresTechnicalNames() {
        XCTAssertTrue(Segments.isChinese("修复 TranslationEngine.swift 里的 bug"))
        XCTAssertTrue(Segments.isChinese("先运行 `swift test --parallel` 再提交"))
        XCTAssertFalse(Segments.isChinese("Rename the 随译 window before you ship the build"))
        XCTAssertFalse(Segments.isChinese("Run the full test suite."))
        // A client in English may show a duration in the language of the system.
        XCTAssertFalse(Segments.isChinese("Worked for 2分钟 32秒"))
        XCTAssertTrue(Segments.isTranslated("Worked for 2分钟 32秒", "已工作 2 分钟 32 秒"))
        XCTAssertTrue(Segments.isChinese("2分钟 32秒"))
        XCTAssertTrue(Segments.isChinese("用 Codex 检查花了 2分钟 32秒"))
    }

    func testAnswerInTheSourceLanguageIsNotATranslation() {
        XCTAssertTrue(Segments.isTranslated("重启随译", "Restart 随译"))
        XCTAssertTrue(Segments.isTranslated("Restart the app now", "现在重启应用"))
        XCTAssertFalse(Segments.isTranslated("重启随译", "重新启动随译"))
        XCTAssertFalse(Segments.isTranslated("用 Codex 检查这段代码", "使用 Codex 检查这段代码"))
        XCTAssertFalse(Segments.isTranslated("Ran a command, used menu bar", "Ran a command, used the menu bar"))
    }

    func testPathsWithChineseFoldersStayWhole() {
        let path = "/Users/me/Developer/翻译助手/dist/随译.app"
        XCTAssertEqual(ProtectedText("点 + 选择 \(path)。").tokens, [path])
        XCTAssertFalse(Segments.keepsNames(of: "选择 \(path)。", in: "Choose /Users/me/Developer/Helper/dist/Suiyi.app."))
    }

    func testOneLostNameDoesNotSpoilTheOtherParagraphs() throws {
        let job = ChatRequest(
            task: .mutual, text: Segments.join(["Open AppModel.swift now.", "先不要改代码。"]),
            profile: ModelProfile(baseURL: "http://127.0.0.1:9/v1", model: "m"))
        let body: [String: Any] = [
            "choices": [
                ["finish_reason": "stop", "message": ["content": "[[1]] 现在打开它。\n[[2]] Do not change the code yet."]]
            ]
        ]
        let result = try job.parse(
            JSONSerialization.data(withJSONObject: body), input: ProtectedText(job.text), elapsed: 1)
        XCTAssertTrue(result.valid)
        let parts = try XCTUnwrap(Segments.split(result.text, count: 2))
        XCTAssertFalse(Segments.keepsNames(of: "Open AppModel.swift now.", in: parts[0]))
        XCTAssertTrue(Segments.keepsNames(of: "先不要改代码。", in: parts[1]))
    }

    func testMutualRequestMasksNamesAndRestoresThem() throws {
        let job = ChatRequest(
            task: .mutual, text: Segments.join(["Open AppModel.swift now.", "先不要改代码。"]),
            profile: ModelProfile(baseURL: "http://127.0.0.1:9/v1", model: "m"))
        let input = ProtectedText(job.text)
        XCTAssertFalse(input.body.contains("AppModel.swift"))
        let token = try XCTUnwrap(input.body.range(of: #"__SY_\w+?_0__"#, options: .regularExpression)).lowerBound
        let name = String(input.body[token...].prefix { !$0.isWhitespace })
        let body: [String: Any] = [
            "choices": [
                [
                    "finish_reason": "stop",
                    "message": ["content": "[[1]] 现在打开 \(name)。\n[[2]] Do not change the code yet."],
                ]
            ]
        ]
        let result = try job.parse(JSONSerialization.data(withJSONObject: body), input: input, elapsed: 1)
        XCTAssertTrue(result.valid)
        XCTAssertEqual(
            Segments.split(result.text, count: 2), ["现在打开 AppModel.swift。", "Do not change the code yet."])
    }
}
