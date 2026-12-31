import XCTest

@testable import Translation

final class PrivacyTests: XCTestCase {
    func testFinalAddressOnlyAllowsCleartextOnLoopback() throws {
        XCTAssertEqual(
            try ModelProfile().endpoint().absoluteString, "https://open.bigmodel.cn/api/paas/v4/chat/completions")
        for host in ["127.0.0.1", "localhost", "[::1]"] {
            let base = "http://\(host):11434/v1"
            XCTAssertEqual(try ModelProfile(baseURL: base + "/").endpoint().absoluteString, base + "/chat/completions")
            XCTAssertEqual(
                try ModelProfile(baseURL: base + "/chat/completions").endpoint().absoluteString,
                base + "/chat/completions")
        }
        for url in [
            "http://example.org", "http://localhost.example.org", "http://127.0.0.1@evil.example",
            "http://127.0.0.1%40evil.example", "https://a:b@example.org", "https://example.org?q=s",
            "https://example.org#a", "file:///tmp/abc", "https://example.org:65536", "https://example.org/../v1",
            "http://localhost:8080\\@example.org", "https://",
        ] {
            XCTAssertThrowsError(try ModelProfile(baseURL: url).endpoint(), url)
        }
    }

    func testCredentialScopeIncludesProfileSchemeHostAndPort() throws {
        let profile = ModelProfile(baseURL: "https://localhost:9000/v1")
        let original = try KeyVault.account(for: profile)
        var other = profile
        other.model = "new-model"
        other.revision += 1
        XCTAssertEqual(try KeyVault.account(for: other), original)
        for address in ["https://example.org:9000/v1", "http://localhost:9000/v1", "https://localhost:9001/v1"] {
            other.baseURL = address
            XCTAssertNotEqual(try KeyVault.account(for: other), original)
        }
        XCTAssertNotEqual(try KeyVault.account(for: .init(baseURL: profile.baseURL)), original)
    }

    func testSensitiveContentIncludesTokensAndCredentials() {
        XCTAssertTrue(TextSafety.isSensitive("使用sk-live1234567890测试"))
        XCTAssertTrue(TextSafety.isSensitive("Header: Bearer abcd12345678"))
        XCTAssertFalse(TextSafety.isSensitive("Please use basic English and ask me one question."))
        for phrase in [
            "key sk-test123456789abc", "api_key = 'example123'", "Authorization: Bearer ABCD1234",
            "ghp_0123456789abcdefghijklmnopqrstuvwxyz", "-----BEGIN RSA PRIVATE KEY-----",
            "0123456789abcdef0123456789abcdef.ABCDEFGHIJKLMNOP", "密码：测试密码", "https://alice:secret@example.com",
            "TOKEN=abcde", "eyJhbGciOiJIUzI1NiJ9.abcdefg12345.ABCabcdef1234",
        ] {
            XCTAssertTrue(TextSafety.isSensitive(phrase), phrase)
        }
        for phrase in [
            "Explain how to use a token.", "先别改代码。", "Please keep user_id unchanged.", "How do I store an API key?",
        ] {
            XCTAssertFalse(TextSafety.isSensitive(phrase), phrase)
        }
    }

    func testPreservesCommandArgumentsAndVariablesInMixedLanguageInput() {
        let source = "先运行 npm run dev，再执行 python3 tools/check.py，查看变量 retryCount 和 $HOME。"
        let masked = ProtectedText(source)
        XCTAssertEqual(masked.tokens, ["npm run dev", "python3 tools/check.py", "retryCount", "$HOME"])
        XCTAssertFalse(
            TextSafety.canInsert(
                "Run npm run build and python3 tools/check.py, then read retryCount and $HOME.", source: source))
    }

    func testCriticalConstraintsCannotBeSilentlyReversed() {
        XCTAssertTrue(TextSafety.canInsert("Ask me before running it.", source: "运行前先问我"))
        XCTAssertFalse(TextSafety.canInsert("Run it, then ask me.", source: "运行前先问我"))
        XCTAssertFalse(TextSafety.canInsert("Please change the code.", source: "Please don't change the code."))
        XCTAssertTrue(
            TextSafety.canInsert(
                "Find the cause of the duplicate requests and suggest two fixes.", source: "找到重复请求的原因，给我两个解决方案。"))
        XCTAssertFalse(TextSafety.canInsert("Find out why the request was sent twice.", source: "找出为什么会重复请求。"))
    }

    func testBrandNamesMayAppearButCodeMayNotBeAddedOrReplaced() {
        for (english, source) in [
            ("Post it on TikTok and star it on GitHub.", "post it in Tiktok and star it in github"),
            ("Add WeChat login to the iPhone app.", "给苹果手机版加上微信登录"),
            ("Test it on macOS, then push UserService to GitHub.", "在 mac 上测试，然后把 UserService 推到 github"),
        ] {
            XCTAssertTrue(TextSafety.canInsert(english, source: source), english)
        }
        for (english, source) in [
            ("Set retryCount to three.", "把重试次数改成三次"), ("Run npm install first.", "先安装依赖"),
            ("Open src/main.ts.", "打开入口文件"), ("Change retryCount.", "change retrycount"),
            ("Change OrderService.", "修改 UserService"), ("Change userService.", "修改 UserService"),
        ] {
            XCTAssertFalse(TextSafety.canInsert(english, source: source), english)
        }
    }

    func testRestoreRequiresIdenticalPlaceholderMultiset() throws {
        let input = "打开 src/client.ts，把 userName 赋给 user_id，运行 `git diff --stat`。"
        let masked = ProtectedText(input)
        for token in ["src/client.ts", "userName", "user_id", "git diff"] {
            XCTAssertFalse(masked.body.contains(token))
        }
        XCTAssertEqual(masked.restored(masked.body), input)
        XCTAssertNil(masked.restored("Please review."))
        XCTAssertNil(masked.restored(masked.body + masked.body))
    }

    func testRecheckAfterManualEditPreservesFilenamesVariablesAndRestrictions() {
        let original = "先别改代码。检查 src/client.ts 中的 retry_count 和 retryCount。"
        let output = "Don't change the code yet. Check retry_count and retryCount in src/client.ts."
        XCTAssertTrue(TextSafety.canInsert(output, source: original))
        for removed in ["src/client.ts", "retryCount", "retry_count", "Don't"] {
            XCTAssertFalse(
                TextSafety.canInsert(output.replacingOccurrences(of: removed, with: ""), source: original), removed)
        }
        XCTAssertFalse(
            TextSafety.canInsert(
                output.replacingOccurrences(of: "src/client.ts", with: "src/client.tsx"), source: original))
        XCTAssertFalse(TextSafety.canInsert("Please fix the files.", source: "只改这个文件。"))
        XCTAssertFalse(TextSafety.canInsert("Please answer me.\n说明：修改了动词", source: "回答我"))
        XCTAssertFalse(TextSafety.canInsert("不要改", source: original))
        XCTAssertFalse(TextSafety.canInsert("API_KEY=abc123456", source: "Whatever"))
    }
}
