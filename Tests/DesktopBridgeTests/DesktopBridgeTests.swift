import XCTest

@testable import DesktopBridge

final class DesktopBridgeTests: XCTestCase {
    let screen = CGRect(x: 100, y: 80, width: 1024, height: 700)
    let workspace = "app://-/local/11223344-ffff-ab12-fc09-4567890abcde"
    let chat = "https://claude.ai/chat/11223344-ffff-ab12-fc09-4567890abcde"

    private func node(
        _ marker: String = "", role: String = "AXGroup", value: String? = nil,
        at y: CGFloat = 200, doc: String? = nil, editable: Bool = false,
        children: [TreeNode] = []
    ) -> TreeNode {
        TreeNode(
            role: role, markers: [marker], frame: CGRect(x: 130, y: y, width: 400, height: 24),
            document: doc, children: { children }, value: { value }, writable: { editable },
            characterCount: { value?.utf16.count })
    }

    private func line(_ value: String, at y: CGFloat = 230) -> TreeNode {
        node(role: "AXStaticText", value: value, at: y)
    }

    private func page(_ children: [TreeNode], url: String? = nil) -> TreeNode {
        TreeNode(role: "AXWebArea", frame: screen, document: url ?? workspace, children: { children })
    }

    private func extract(_ page: TreeNode, _ client: DesktopClient = .codex) throws -> Reading {
        try ConversationTree(client: client, bounds: screen).read(page)
    }

    func testLatestVisibleAssistantOnly() throws {
        let content = page([
            node("assistant-message", children: [line("Older reply.")]),
            node("user-message", children: [line("Ignore me.")]),
            node(
                "assistant-message",
                children: [
                    line("Look at the retry logic."),
                    node("code-block", children: [line("secret inside code")]),
                    node("tool-call", children: [line("tool result")]),
                    node("diff-editor", children: [line("diff")]),
                    node(role: "AXButton", children: [line("Click")]),
                    line("I have not changed any files."),
                ]),
            node("sidebar", children: [node("assistant-message", children: [line("Another task.")])]),
            node("assistant-message", at: 1500, children: [line("Out of view.", at: 1500)]),
        ])
        XCTAssertEqual(try extract(content).text, "Look at the retry logic.\nI have not changed any files.")
    }

    func testClaudeScopedMarkersAndCodeOnlyTail() throws {
        let web = page(
            [
                node("font-claude-response", children: [line("May I explain?")]),
                node("font-claude-response", children: [node("code", children: [line("no")])]),
                node("artifact-panel", children: [node("font-claude-response", children: [line("irrelevant")])]),
            ], url: chat)
        XCTAssertEqual(try extract(web, .claude).text, "May I explain?")
        XCTAssertThrowsError(try extract(web, .codex))
    }

    func testUnknownRoleOrAmbiguousOrUnrelatedWorkspacesAreNeverRead() {
        XCTAssertThrowsError(try extract(page([line("assistant-message"), line("Unmarked text.")])))
        let reply = node("assistant-message", children: [line("Hello there.")])
        for url in ["app://-/settings", "https://chatgpt.com/c/123456789", "https://other.invalid/chat/123456789"] {
            XCTAssertThrowsError(try extract(page([reply], url: url)))
        }
        let root = TreeNode(role: "AXWindow", frame: screen, children: { [self.page([reply]), self.page([reply])] })
        XCTAssertThrowsError(try extract(root))
        XCTAssertThrowsError(
            try extract(page([node("assistant-message", children: [line("git status"), line("let x = 1")])])))
    }

    func testSessionChangeInvalidatesIdentityWithoutSendingDocument() throws {
        let reply = node("assistant-message", children: [line("Hello there.")])
        let first = try extract(page([reply]))
        let second = try extract(page([reply], url: "app://-/local/51426820-1553-11ed-b939-0242ac120002"))
        XCTAssertNotEqual(first.sessionID, second.sessionID)
        XCTAssertFalse(first.sessionID.contains("11223344"))
    }

    func testNonAssistantTextIsNotFetched() throws {
        let forbidden = TreeNode(
            role: "AXStaticText", frame: screen,
            value: {
                XCTFail("User content must not be fetched")
                return "Private"
            })
        let result = try extract(
            page([
                node("user-message", children: [forbidden]),
                node("assistant-message", children: [line("Reply here.")]),
            ]))
        XCTAssertEqual(result.text, "Reply here.")
    }

    func testWindowPairingRefusesStackedWindowsAndAcceptsRounding() {
        let close = screen.offsetBy(dx: 0.5, dy: -0.5)
        XCTAssertEqual(WindowLookup.uniqueMatch(screen, axFrames: [screen], cgFrames: [close]), 0)
        XCTAssertNil(WindowLookup.uniqueMatch(screen, axFrames: [screen, close], cgFrames: [screen]))
        XCTAssertNil(WindowLookup.uniqueMatch(screen, axFrames: [screen], cgFrames: [screen, close]))
        XCTAssertNil(WindowLookup.uniqueMatch(screen, axFrames: [screen], cgFrames: [screen.offsetBy(dx: 12, dy: 0)]))
    }

    func testEmbeddedTasksAndCommandsCannotBeMistakenForConversationBody() throws {
        let reply = node(
            "assistant-message",
            children: [
                line("The retry logic caused the duplicate requests."),
                line("console.log('private')"),
                node("inline-code", children: [line("not for translation")]),
            ])
        let nested = page([page([reply], url: "app://-/local/51426820-1553-11ed-b939-0242ac120002")])
        XCTAssertThrowsError(try ConversationTree(client: .codex, bounds: screen).sessionID(nested))
        XCTAssertEqual(try extract(page([reply])).text, "The retry logic caused the duplicate requests.")
    }

    func testSessionOnlyInspectionDoesNotReadAssistantValues() throws {
        let protected = TreeNode(
            role: "AXStaticText", frame: screen,
            value: {
                XCTFail("Checking session identity should not fetch content")
                return nil
            })
        let web = page([node("assistant-message", children: [protected])])
        let scanner = ConversationTree(client: .codex, bounds: screen)
        XCTAssertFalse(try scanner.sessionID(web).isEmpty)
    }

    func testAnAcronymInsideChineseDoesNotTriggerAutomaticTranslation() {
        let text = node("assistant-message", children: [line("请在设置里确认 API 地址。")])
        XCTAssertThrowsError(try extract(page([text])))
    }

    func testRequiresOneKnownEmptyWritableEditorAndNoAttachments() throws {
        let reply = node("assistant-message", children: [line("A short answer.")])
        let editor = node("prompt-textarea", role: "AXTextArea", value: "", editable: true)
        let composer = node("codex-composer", children: [editor])
        XCTAssertNotNil(try extract(page([reply, composer])).editor)
        for children in [
            [editor], [composer, composer],
            [node("codex-composer", children: [editor, node("attachment")])],
            [node("codex-composer", children: [editor, node("unknown-file")])],
            [
                node(
                    "codex-composer",
                    children: [node("prompt-textarea", role: "AXTextArea", value: " ", editable: true)])
            ],
            [node("codex-composer", children: [node("prompt-textarea", role: "AXTextArea", value: "")])],
        ] {
            XCTAssertNil(try extract(page([reply] + children)).editor)
        }
    }
}
