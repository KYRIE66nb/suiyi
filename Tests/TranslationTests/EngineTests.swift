import XCTest

@testable import Translation

private func payload(_ request: URLRequest) throws -> [[String: String]] {
    let data = try XCTUnwrap(request.httpBody)
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(Set(json.keys), ["model", "stream", "messages"])
    XCTAssertEqual(json["stream"] as? Bool, false)
    let messages = try XCTUnwrap(json["messages"] as? [[String: String]])
    XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
    return messages
}

private func reply(_ text: String, status: Int = 200, reason: String = "stop") throws -> (Data, HTTPURLResponse) {
    let body: [String: Any] = [
        "choices": [["finish_reason": reason, "message": ["content": text, "reasoning_content": "Private"]]],
        "usage": ["prompt_tokens": 7, "completion_tokens": 6, "total_tokens": 13],
    ]
    let response = HTTPURLResponse(
        url: URL(string: "https://example.org")!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
    return (try JSONSerialization.data(withJSONObject: body), response)
}

private actor Recorder {
    var calls: [String] = []
    var peak = 0
    private var active = 0
    private var paused: Set<String> = []

    func pause(_ names: Set<String>) { paused = names }

    func accept(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let content = try XCTUnwrap(payload(request).last?["content"])
        calls.append(content)
        active += 1
        peak = max(active, peak)
        defer { active -= 1 }
        while paused.contains(content) { try await Task.sleep(nanoseconds: 1_000_000) }
        return try reply(content)
    }

    func waitUntilStarted(_ n: Int) async throws {
        for _ in 0..<500 {
            if calls.count >= n { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Timed out waiting for requests")
    }
}

final class EngineTests: XCTestCase {
    private let local = ModelProfile(baseURL: "http://127.0.0.1:11434/v1")
    private let remote = ModelProfile(baseURL: "https://example.org/v1")

    func testConnectionUsesOnlyProvidedKeyAndFixedSentenceNeverCached() async throws {
        let recorder = Recorder()
        let engine = TranslationEngine(
            fetch: { request in
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.absoluteString, "https://example.org/v1/chat/completions")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
                _ = try await recorder.accept(request)
                return try reply("我需要一点提示。")
            },
            lookup: { _ in
                XCTFail("Must not look up a stored key")
                return nil
            })
        for _ in 0..<2 {
            let result = try await engine.test(profile: remote, key: "test-key")
            XCTAssertEqual(result.text, "我需要一点提示。")
            XCTAssertEqual(result.tokens, 13)
            XCTAssertFalse(result.cached)
        }
        let calls = await recorder.calls
        XCTAssertEqual(calls, ["I need a hint.", "I need a hint."])
    }

    func testRejectsNonChineseConnectionTestAndMissingRemoteKey() async throws {
        let engine = TranslationEngine(fetch: { _ in try reply("I need a hint.") }, lookup: { _ in nil })
        do {
            _ = try await engine.test(profile: remote, key: "test")
            XCTFail("An English echo is not a valid test response")
        } catch { XCTAssertEqual(error as? TranslationError, .notChinese) }
        do {
            _ = try await engine.run(.read, text: "Hello", profile: remote)
            XCTFail("Missing credentials")
        } catch { XCTAssertEqual(error as? TranslationError, .invalidKey) }
    }

    func testLocalServiceHasNoAuthAndReceivesOnlyPlaceholders() async throws {
        let engine = TranslationEngine(
            fetch: { request in
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                let user = try XCTUnwrap(payload(request).last?["content"])
                XCTAssertFalse(user.contains("src/main.ts"))
                XCTAssertFalse(user.contains("user_id"))
                XCTAssertFalse(user.contains("git status"))
                return try reply(user)
            }, lookup: { _ in nil })
        let source = "Open src/main.ts and check user_id. Run `git status`."
        let result = try await engine.run(.write(style: "自然口语"), text: source, profile: local)
        XCTAssertTrue(result.valid)
        XCTAssertEqual(result.text, source)
    }

    func testSensitiveInputOrContextNeverConsultsKeychainOrNetwork() async throws {
        let engine = TranslationEngine(
            fetch: { _ in
                XCTFail()
                return try reply("ignored")
            },
            lookup: { _ in
                XCTFail()
                return nil
            })
        for (task, text) in [(TranslationTask.read, "token=sample"), (.usage(sentence: "password=sample"), "sample")] {
            do {
                _ = try await engine.run(task, text: text, profile: local)
                XCTFail("Sensitive request")
            } catch { XCTAssertEqual(error as? TranslationError, .sensitive) }
        }
    }

    func testCorrectionSplitsOnlyWhenTwoFieldsAreValid() async throws {
        for (content, valid) in [
            ("Explain it to me.\n向某人解释用 explain to someone。", true),
            ("Explain it to me.", false), ("Explain it to me.\nEnglish only.", false),
            ("Explain it to me.\n中文说明\nAnother line", false), ("中文。\n解释。", false),
        ] {
            let engine = TranslationEngine(fetch: { _ in try reply(content) }, lookup: { _ in nil })
            let result = try await engine.run(.correct, text: "Explain me it.", profile: local)
            XCTAssertEqual(result.valid, valid)
            XCTAssertEqual(result.text, valid ? "Explain it to me." : content)
            XCTAssertEqual(result.note, valid ? "向某人解释用 explain to someone。" : nil)
        }
    }

    func testCorrectionAcceptsRestoredBrandCapitalization() async throws {
        let english =
            "I want to promote this software on TikTok. You can learn about it first, then make a video encouraging people to use it and give it a star on GitHub."
        let note = "表示“了解某个东西”时，可以用 learn about；表示“鼓励别人做某事”时，可以用 encourage people to do something。"
        let engine = TranslationEngine(fetch: { _ in try reply(english + "\n" + note) }, lookup: { _ in nil })
        let source =
            "I want promote this software in Tiktok ,you can learning this first,and make a vedio with it to let someone ues it and give me a star in github"
        let result = try await engine.run(.correct, text: source, profile: local)
        XCTAssertTrue(result.valid)
        XCTAssertEqual(result.text, english)
        XCTAssertEqual(result.note, note)
    }

    func testInvalidPlaceholderAndEmptyOrTruncatedContentAreNotUsable() async throws {
        let engine = TranslationEngine(fetch: { _ in try reply("Lost the filename.") }, lookup: { _ in nil })
        let result = try await engine.run(.write(style: "简短指令"), text: "修改 hello.txt", profile: local)
        XCTAssertFalse(result.valid)
        for (text, reason, expected) in [
            ("  ", "stop", TranslationError.invalidReply), ("Incomplete", "length", .truncated),
        ] {
            let service = TranslationEngine(fetch: { _ in try reply(text, reason: reason) }, lookup: { _ in nil })
            do {
                _ = try await service.run(.read, text: "Hello", profile: local)
                XCTFail("Unsafe response accepted")
            } catch { XCTAssertEqual(error as? TranslationError, expected) }
        }
    }

    func testCacheSeparatesTaskStyleAndRevisionAndExplicitRefresh() async throws {
        let recorder = Recorder()
        let engine = TranslationEngine(fetch: { try await recorder.accept($0) }, lookup: { _ in nil })
        var profile = local
        for (task, refresh, cached) in [
            (TranslationTask.read, false, false), (.read, false, true), (.read, true, false),
            (.write(style: "正式表达"), false, false), (.write(style: "自然口语"), false, false),
            (.write(style: "自然口语"), false, true),
        ] {
            let result = try await engine.run(task, text: "Hello", profile: profile, refresh: refresh)
            XCTAssertEqual(result.cached, cached)
            XCTAssertEqual(result.tokens, cached ? 0 : 13)
        }
        profile.revision += 1
        let result = try await engine.run(.read, text: "Hello", profile: profile)
        XCTAssertFalse(result.cached)
        let calls = await recorder.calls
        XCTAssertEqual(calls.count, 5)
    }

    func testCacheEvictsLeastRecentlyUsedEntryAfterTwoHundred() async throws {
        let engine = TranslationEngine(fetch: { _ in try reply("译文") }, lookup: { _ in nil })
        for i in 1...200 { _ = try await engine.run(.read, text: "input \(i)", profile: local) }
        for (i, cached) in [(1, true), (201, false), (1, true), (2, false)] {
            let result = try await engine.run(.read, text: "input \(i)", profile: local)
            XCTAssertEqual(result.cached, cached)
        }
    }

    func testQueuePrioritizesWritingAndDeduplicatesRequests() async throws {
        let recorder = Recorder()
        await recorder.pause(["first", "second"])
        let engine = TranslationEngine(fetch: { try await recorder.accept($0) }, lookup: { _ in nil })
        let a = Task { [local] in try await engine.run(.read, text: "first", profile: local) }
        let b = Task { [local] in try await engine.run(.read, text: "second", profile: local) }
        try await recorder.waitUntilStarted(2)
        let c = Task { [local] in try await engine.run(.read, text: "last", profile: local) }
        let d = Task { [local] in try await engine.run(.write(style: "自然口语"), text: "urgent", profile: local) }
        let e = Task { [local] in try await engine.run(.read, text: "last", profile: local) }
        // Release a single slot so concurrent network scheduling cannot reorder the two jobs.
        try await Task.sleep(nanoseconds: 20_000_000)
        await recorder.pause(["first"])
        try await recorder.waitUntilStarted(4)
        await recorder.pause([])
        for task in [a, b, c, d, e] { _ = try await task.value }
        let calls = await recorder.calls
        let peak = await recorder.peak
        XCTAssertEqual(peak, 2)
        XCTAssertEqual(calls.suffix(2), ["urgent", "last"])
        XCTAssertEqual(calls.count, 4)
    }

    func testCancellationStopsBothRunningAndWaitingJobs() async throws {
        let recorder = Recorder()
        await recorder.pause(["one", "two"])
        let engine = TranslationEngine(fetch: { try await recorder.accept($0) }, lookup: { _ in nil })
        let a = Task { [local] in try await engine.run(.read, text: "one", profile: local) }
        let b = Task { [local] in try await engine.run(.read, text: "two", profile: local) }
        try await recorder.waitUntilStarted(2)
        let c = Task { [local] in try await engine.run(.read, text: "three", profile: local) }
        c.cancel()
        await engine.cancelAll()
        for task in [a, b, c] {
            do {
                _ = try await task.value
                XCTFail("Cancelled request returned")
            } catch { XCTAssertTrue(error is CancellationError) }
        }
        let calls = await recorder.calls
        XCTAssertEqual(calls.count, 2)
    }

    func testRateLimitStopsNewRequestsForAffectedService() async throws {
        let recorder = Recorder()
        let engine = TranslationEngine(
            fetch: { request in
                _ = try await recorder.accept(request)
                return try reply("Private error details", status: 429)
            }, lookup: { _ in nil })
        for word in ["one", "two"] {
            do {
                _ = try await engine.run(.read, text: word, profile: local)
                XCTFail("Expected rate limit")
            } catch { XCTAssertEqual(error as? TranslationError, .rateLimited) }
        }
        let calls = await recorder.calls
        XCTAssertEqual(calls, ["one"])
    }

    func testTestingAnotherProviderCannotPauseCurrentProfile() async throws {
        let engine = TranslationEngine(
            fetch: { request in
                if request.url?.host == "example.org" { return try reply("拒绝", status: 429) }
                return try reply("测试正常")
            }, lookup: { _ in nil })
        var edit = local
        edit.baseURL = remote.baseURL
        do {
            _ = try await engine.test(profile: edit, key: "new")
            XCTFail("Expected rate limit")
        } catch { XCTAssertEqual(error as? TranslationError, .rateLimited) }
        let result = try await engine.run(.read, text: "Still working?", profile: local)
        XCTAssertEqual(result.text, "测试正常")
    }

    func testUsageSendsSelectionAndSentenceOnlyAsUserInput() async throws {
        let engine = TranslationEngine(
            fetch: { request in
                let messages = try payload(request)
                XCTAssertFalse(messages[0]["content"]!.contains("trace it"))
                XCTAssertEqual(messages[1]["content"], "选中短语：trace it\n所在句子：Can you trace it?")
                return try reply("追查。Can you trace it? 你能追查一下吗？")
            }, lookup: { _ in nil })
        let result = try await engine.run(.usage(sentence: "Can you trace it?"), text: "trace it", profile: local)
        XCTAssertTrue(result.valid)
        XCTAssertEqual(result.text, "追查。Can you trace it? 你能追查一下吗？")
    }

    func testBigModelAuthErrorKeepsOnlyKnownCodeAndNotServerMessage() async throws {
        for code in ["1000", "1001", "1003", "1005"] {
            let engine = TranslationEngine(
                fetch: { request in
                    let response = HTTPURLResponse(
                        url: try XCTUnwrap(request.url), statusCode: 401, httpVersion: nil, headerFields: nil)!
                    let data = try JSONSerialization.data(withJSONObject: [
                        "error": ["code": code, "message": "sensitive echo"]
                    ])
                    return (data, response)
                }, lookup: { _ in nil })
            do {
                _ = try await engine.test(profile: ModelProfile(), key: "synthetic")
                XCTFail("Authentication failure must not pass verification")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("401"))
                XCTAssertTrue(error.localizedDescription.contains(code))
                XCTAssertFalse(error.localizedDescription.contains("sensitive echo"))
                XCTAssertFalse(error.localizedDescription.contains("模型和服务地址"))
            }
        }
    }

    func testUnknownErrorOrOtherProviderCannotSpoofBigModel() async throws {
        for profile in [ModelProfile(), remote] {
            let code = profile == remote ? "1000" : "1000 extra text"
            let engine = TranslationEngine(
                fetch: { request in
                    let response = HTTPURLResponse(
                        url: try XCTUnwrap(request.url), statusCode: 401, httpVersion: nil, headerFields: nil)!
                    let data = try JSONSerialization.data(withJSONObject: [
                        "error": ["code": code, "message": "private echo"]
                    ])
                    return (data, response)
                }, lookup: { _ in nil })
            do {
                _ = try await engine.test(profile: profile, key: "synthetic")
                XCTFail("Expected HTTP failure")
            } catch {
                XCTAssertEqual(error as? TranslationError, .http(401))
                XCTAssertFalse(error.localizedDescription.contains("echo"))
            }
        }
    }

    func testFailureDoesNotExposeServerBody() async throws {
        let engine = TranslationEngine(
            fetch: { _ in try reply("private information", status: 401) }, lookup: { _ in nil })
        do {
            _ = try await engine.run(.read, text: "Hello", profile: local)
            XCTFail("Expected HTTP error")
        } catch {
            XCTAssertEqual(error as? TranslationError, .http(401))
            XCTAssertFalse(error.localizedDescription.contains("private information"))
        }
    }
}
