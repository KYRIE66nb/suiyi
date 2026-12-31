import Network
import Translation
import XCTest

@testable import DesktopBridge
@testable import SuiYi

private actor SampleClient: DesktopReading {
    private let window: DesktopWindow
    var sessionID = "first"
    var text = "I traced"
    init(window: DesktopWindow) { self.window = window }
    func windows(_ client: DesktopClient) -> [DesktopWindow] { [window] }
    func read(_ window: DesktopWindow) -> DesktopSnapshot {
        DesktopSnapshot(window: window, sessionID: sessionID, messageID: "reply", text: text, editor: nil)
    }
    func session(_ window: DesktopWindow) -> String { sessionID }
    func selection(_ window: DesktopWindow) -> String { "" }
    func update(_ message: String, session: String = "first") {
        sessionID = session
        text = message
    }
}

final class LoopbackTests: XCTestCase {
    @MainActor func testBigModelWireFormatAndAuthorizationWithSyntheticKey() async throws {
        let key = String(repeating: "a9", count: 16) + ".MixedCaseSample7"
        let server = try Loopback()
        defer { server.stop() }
        let model = try await server.start()
        server.expectedPath = "/api/paas/v4/chat/completions"
        server.expectedAuthorization = "Bearer " + key
        let profile = ModelProfile(baseURL: String(server.url.dropLast(3)) + "/api/paas/v4/")
        let work = Task { try await model.engine.test(profile: profile, key: " " + key + "\n") }
        let request = try await server.next()
        XCTAssertEqual(request.model, "glm-5.3-flash")
        XCTAssertEqual(request.input, "I need a hint.")
        try request.respond("我需要一点提示。")
        let result = try await work.value
        XCTAssertTrue(result.valid)
        XCTAssertEqual(server.received, 1)
    }

    @MainActor func testPreviewStreamingFocusAndShortcutWithSyntheticClient() async throws {
        let server = try Loopback()
        defer { server.stop() }
        let window = DesktopWindow(
            id: "chat", client: .codex, pid: 913, windowID: 7,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600), title: "", isMinimized: false, isFocused: true)
        let client = SampleClient(window: window)
        var front = FrontApp(processIdentifier: getpid(), bundleIdentifier: "local.suiyi.desktop")
        let model = try await server.start(bridge: client, foreground: { front })
        model.prefs.clients.insert(.codex)
        model.select(window)
        model.inspect(window)
        await model.selectionJob?.value
        XCTAssertNotNil(model.preview)
        XCTAssertEqual(server.received, 0)
        model.usePreview(follow: true)
        front = FrontApp(processIdentifier: 913, bundleIdentifier: "com.openai.codex")
        model.frontID = front.processIdentifier
        await model.poll()
        await client.update("I traced the duplicate requests to the retry logic.")
        await model.poll()
        let row = try XCTUnwrap(model.book.current.rows.last)
        let pending = try XCTUnwrap(model.reads[row.id])
        let request = try await server.next()
        XCTAssertEqual(request.input, "I traced the duplicate requests to the retry logic.")
        try request.respond("我发现重复请求是重试逻辑导致的。")
        await pending.value
        await model.poll()
        XCTAssertEqual(server.received, 1)
        XCTAssertEqual(model.book.current.rows.count, 1)
        XCTAssertEqual(model.book.current.rows.last?.chinese, "我发现重复请求是重试逻辑导致的。")
        model.englishChanged("Only in the first session.")
        await client.update("New session.", session: "second")
        let ready = await model.prepareWriting()
        XCTAssertTrue(ready)
        XCTAssertEqual(model.book.target.session, "second")
        XCTAssertTrue(model.book.current.draft.english.isEmpty)
        front = FrontApp(processIdentifier: 914, bundleIdentifier: "other")
        model.foregroundChanged()
        XCTAssertEqual(model.book.target, .manual)
        XCTAssertFalse(model.canAutoRead)
        XCTAssertNil(model.snapshot)
        model.screenLocked(true)
        XCTAssertFalse(model.canAutoRead)
        XCTAssertNil(model.preview)
    }

    @MainActor func testOnlyLastChineseDraftReachesServer() async throws {
        let server = try Loopback()
        defer { server.stop() }
        let model = try await server.start()
        model.prefs.autoDraft = true
        model.sourceChanged("只解释，别改文件", composing: false)
        let discarded = try XCTUnwrap(model.writing)
        let started = ContinuousClock.now
        model.sourceChanged("只问我一个问题", composing: false)
        let current = try XCTUnwrap(model.writing)
        let request = try await server.next()
        XCTAssertGreaterThanOrEqual(started.duration(to: .now), .milliseconds(700))
        XCTAssertEqual(request.input, "只问我一个问题")
        try request.respond("Ask me just one question.")
        await discarded.value
        await current.value
        XCTAssertEqual(server.received, 1)
        XCTAssertEqual(model.book.current.draft.english, "Ask me just one question.")
    }

    @MainActor func testEditingEnglishWinsOverInFlightTranslation() async throws {
        let server = try Loopback()
        defer { server.stop() }
        let model = try await server.start()
        model.sourceChanged("给我一个提示", composing: false)
        model.write()
        let work = try XCTUnwrap(model.writing)
        let request = try await server.next()
        model.englishChanged("Please give me a hint.")
        try request.respond("A hint, please.")
        await work.value
        model.prefs.autoDraft = true
        model.sourceChanged("再给一个提示", composing: false)
        XCTAssertEqual(model.book.current.draft.english, "Please give me a hint.")
        XCTAssertFalse(model.busyWriting)
    }

    @MainActor func testChangingServiceDropsInFlightResponseAndDoesNotResend() async throws {
        let server = try Loopback()
        defer { server.stop() }
        let model = try await server.start()
        model.book.current.input = "Previous answer."
        model.readInput()
        let work = try XCTUnwrap(model.reads.values.first)
        let old = try await server.next()
        let other = ModelProfile(name: "Other", baseURL: server.url, model: "second")
        model.prefs.profiles.append(other)
        model.activate(other)
        try old.respond("旧答案。")
        await work.value
        let row = try XCTUnwrap(model.book.current.rows.first)
        XCTAssertNil(row.chinese)
        XCTAssertTrue(model.translating.isEmpty)
        model.retry(row)
        let retry = try XCTUnwrap(model.reads[row.id])
        let new = try await server.next()
        XCTAssertEqual(new.model, "second")
        try new.respond("新的翻译。")
        await retry.value
        XCTAssertEqual(server.received, 2)
        XCTAssertEqual(model.book.current.rows.first?.chinese, "新的翻译。")
    }

    @MainActor func testLateDraftDoesNotLeakIntoAnotherSession() async throws {
        let server = try Loopback()
        defer { server.stop() }
        let model = try await server.start()
        let old = Conversation(client: "claude", window: "1", session: "a")
        model.switchPage(old)
        model.sourceChanged("等一下", composing: false)
        model.write()
        let work = try XCTUnwrap(model.writing)
        let request = try await server.next()
        model.switchPage(Conversation(client: "claude", window: "1", session: "b"))
        try request.respond("Wait a second.")
        await work.value
        XCTAssertEqual(model.book.current.draft.english, "")
        model.switchPage(old)
        XCTAssertEqual(model.book.current.draft.source, "等一下")
        XCTAssertEqual(model.book.current.draft.english, "")
    }

    @MainActor func testTruncatedRewriteLeavesOldDraftVisibleButNotActionable() async throws {
        let server = try Loopback()
        defer { server.stop() }
        let model = try await server.start()
        model.englishChanged("Ask me one question.")
        model.write(correct: true)
        let work = try XCTUnwrap(model.writing)
        let request = try await server.next()
        try request.respond("Ask me", finish: "length")
        await work.value
        XCTAssertEqual(model.book.current.draft.english, "Ask me one question.")
        XCTAssertFalse(model.canCopy)
        model.englishChanged("Ask me one more question.")
        XCTAssertTrue(model.canCopy)
    }

    @MainActor func testUnstructuredCorrectionIsDisplayOnly() async throws {
        let server = try Loopback()
        defer { server.stop() }
        let model = try await server.start()
        model.englishChanged("Explain me this.")
        model.write(correct: true)
        let work = try XCTUnwrap(model.writing)
        let request = try await server.next()
        try request.respond("改为 Explain this to me.")
        await work.value
        XCTAssertEqual(model.book.current.draft.raw, "改为 Explain this to me.")
        XCTAssertFalse(model.canCopy)
        XCTAssertFalse(model.canFill)
    }

    @MainActor func testCorrectionKeepsNoteOutOfEnglishAndReadingRows() async throws {
        let server = try Loopback()
        defer { server.stop() }
        let model = try await server.start()
        model.book.current.input = "This is a sample."
        model.readInput()
        let read = try XCTUnwrap(model.reads.values.first)
        let first = try await server.next()
        try first.respond("这是一个示例。")
        await read.value
        model.englishChanged("Explain me this.")
        model.write(correct: true)
        let work = try XCTUnwrap(model.writing)
        let edit = try await server.next()
        XCTAssertEqual(edit.input, "Explain me this.")
        try edit.respond("Explain this to me.\n用 to me 表示向我解释。")
        await work.value
        XCTAssertEqual(model.book.current.draft.english, "Explain this to me.")
        XCTAssertEqual(model.book.current.draft.note, "用 to me 表示向我解释。")
        XCTAssertTrue(model.canCopy)
        XCTAssertEqual(model.book.current.rows.map(\.chinese), ["这是一个示例。"])
    }

    @MainActor private func activateTestOnlyProfile(_ model: AppModel) throws {
        var profile = try XCTUnwrap(model.active)
        profile.testOnly = true
        model.prefs.profiles = [profile]
        model.activate(profile)
    }

    @MainActor func testTrialProfileOnlyTranslatesChineseDraftOnManualRequest() async throws {
        let server = try Loopback()
        defer { server.stop() }
        let model = try await server.start()
        try activateTestOnlyProfile(model)
        model.prefs.autoDraft = true
        model.sourceChanged("给我一个提示", composing: false)
        XCTAssertNil(model.writing)

        model.write()
        let work = try XCTUnwrap(model.writing)
        let request = try await server.next()
        XCTAssertEqual(request.input, "给我一个提示")
        try request.respond("Give me a hint.")
        await work.value
        XCTAssertEqual(server.received, 1)
        XCTAssertEqual(model.book.current.draft.english, "Give me a hint.")
    }

    @MainActor func testTrialProfileOnlyTranslatesManuallySubmittedReadingInput() async throws {
        let server = try Loopback()
        defer { server.stop() }
        let model = try await server.start(foreground: {
            FrontApp(processIdentifier: 913, bundleIdentifier: "com.openai.codex")
        })
        model.prefs.clients.insert(.codex)
        model.prefs.approved.insert(.codex)
        try activateTestOnlyProfile(model)
        model.receiveAuto(message: "reply", text: "Automatic reply.")
        XCTAssertTrue(model.reads.isEmpty)

        model.book.current.input = "Manual input."
        model.readInput()
        let work = try XCTUnwrap(model.reads.values.first)
        let request = try await server.next()
        XCTAssertEqual(request.input, "Manual input.")
        try request.respond("手动输入。")
        await work.value
        XCTAssertEqual(server.received, 1)
        XCTAssertEqual(model.book.current.rows.last?.chinese, "手动输入。")
    }
}

// Hold replies until the test changes the UI state, with no timing race.
@MainActor private final class Loopback {
    struct Request {
        let connection: NWConnection
        let model: String
        let input: String

        func respond(_ text: String, finish: String = "stop") throws {
            let data = try JSONSerialization.data(withJSONObject: [
                "choices": [["finish_reason": finish, "message": ["content": text]]]
            ])
            let head =
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + data, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    var expectedPath = "/v1/chat/completions"
    var expectedAuthorization: String?
    private let listener: NWListener
    private var pending: [Request] = []
    private var clients: [NWConnection] = []
    private(set) var received = 0
    private(set) var url = ""

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start(
        bridge: any DesktopReading = AccessQueue(),
        foreground: @escaping () -> FrontApp? = { nil }
    ) async throws -> AppModel {
        listener.newConnectionHandler = { [weak self] client in
            Task { @MainActor in
                guard let self else {
                    client.cancel()
                    return
                }
                self.clients.append(client)
                client.start(queue: .main)
                self.receive(client)
            }
        }
        listener.start(queue: .main)
        // A listener bound to .any can expose port zero before it reaches .ready.
        try await waitFor { (listener.port?.rawValue ?? 0) > 0 }
        let port = try XCTUnwrap(listener.port)
        url = "http://127.0.0.1:\(port.rawValue)/v1"
        let model = AppModel(defaults: nil, bridge: bridge, foreground: foreground)
        let profile = ModelProfile(name: "Local", baseURL: url, model: "first")
        model.prefs.profiles = [profile]
        model.activate(profile)
        return model
    }

    func stop() {
        listener.cancel()
        for client in clients { client.cancel() }
    }

    func next() async throws -> Request {
        try await waitFor { !pending.isEmpty }
        return pending.removeFirst()
    }

    private func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            if ContinuousClock.now > deadline { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func receive(_ client: NWConnection, previous: Data = Data()) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] chunk, _, _, _ in
            Task { @MainActor in
                guard let self, let chunk, !chunk.isEmpty else {
                    client.cancel()
                    return
                }
                let data = previous + chunk
                guard data.count < 32768 else {
                    client.cancel()
                    return
                }
                guard let split = data.range(of: Data("\r\n\r\n".utf8)) else {
                    return self.receive(client, previous: data)
                }
                let original = String(decoding: data[..<split.lowerBound], as: UTF8.self)
                let header = original.lowercased()
                let body = data[split.upperBound...]
                guard
                    let length = header.components(separatedBy: "\r\n").first(where: { $0.hasPrefix("content-length:") }
                    ),
                    let size = Int(length.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces))
                else {
                    XCTFail("Expected Content-Length")
                    client.cancel()
                    return
                }
                guard body.count >= size else { return self.receive(client, previous: data) }
                XCTAssertTrue(original.hasPrefix("POST " + self.expectedPath + " "))
                let auth = original.components(separatedBy: "\r\n")
                    .filter { $0.lowercased().hasPrefix("authorization:") }
                    .map { String($0.dropFirst("authorization:".count)).trimmingCharacters(in: .whitespaces) }
                XCTAssertTrue(auth == [self.expectedAuthorization].compactMap { $0 }, "Unexpected Authorization header")
                XCTAssertTrue(header.contains("content-type: application/json"))
                guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                    let name = json["model"] as? String, let messages = json["messages"] as? [[String: String]],
                    let input = messages.last?["content"]
                else {
                    XCTFail("Invalid Chat Completions body")
                    client.cancel()
                    return
                }
                self.received += 1
                self.pending.append(Request(connection: client, model: name, input: input))
            }
        }
    }
}
