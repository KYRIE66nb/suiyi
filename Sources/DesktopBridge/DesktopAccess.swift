import AppKit
import ApplicationServices

public enum DesktopClient: String, CaseIterable, Codable, Sendable {
    case codex, claude
    public var name: String { self == .codex ? "Codex" : "Claude" }
    public var bundleID: String { self == .codex ? "com.openai.codex" : "com.anthropic.claudefordesktop" }
}

public struct DesktopWindow: Identifiable, Equatable, Sendable {
    public let id: String
    public let client: DesktopClient
    public let pid: pid_t
    public let windowID: CGWindowID?
    public let frame: CGRect
    public let title: String
    public let isMinimized: Bool
    public let isFocused: Bool

    public init(
        id: String, client: DesktopClient, pid: pid_t, windowID: CGWindowID?, frame: CGRect,
        title: String, isMinimized: Bool, isFocused: Bool
    ) {
        self.id = id
        self.client = client
        self.pid = pid
        self.windowID = windowID
        self.frame = frame
        self.title = title
        self.isMinimized = isMinimized
        self.isFocused = isFocused
    }
}

public struct DesktopSnapshot: Equatable {
    public let window: DesktopWindow
    public let sessionID: String
    public let messageID: String
    public let text: String
    public var canFill: Bool { editor != nil }
    let editor: AXUIElement?
}

enum BridgeError: LocalizedError {
    case permission, changed, ambiguous, noAssistant, noSelection, unsafeInput, unavailable
    var errorDescription: String? {
        switch self {
        case .permission: return "未获得辅助功能权限。仍可手动粘贴或框选识别。"
        case .changed: return "窗口已切换、最小化或关闭，请重新选择。"
        case .ambiguous: return "无法确认当前任务或会话。请框选回复区，或手动粘贴。"
        case .noAssistant: return "未识别到可见的英文助手回复。请框选回复区，或手动粘贴。"
        case .noSelection: return "未读取到所选窗口中的选区，请手动粘贴。"
        case .unsafeInput: return "无法确认原会话的空输入框，请复制英文后自行粘贴。"
        case .unavailable: return "客户端未公开文字辅助接口。可用区域识别或手动粘贴。"
        }
    }
}

public enum DesktopAccess {
    public static var trusted: Bool { AXIsProcessTrusted() }

    public static func windows(_ client: DesktopClient) -> [DesktopWindow] {
        WindowLookup.records(client).map(\.window)
    }

    // Only in response to an explicit control. Do not set this flag on launch,
    // when enumerating windows, or when polling a foreground application.
    public static func enableTextAccess(_ window: DesktopWindow) throws {
        let live = try WindowLookup.resolve(window)
        let key = "AXManualAccessibility" as CFString
        var allowed = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(live.application, key, &allowed) == .success,
            allowed.boolValue,
            AXUIElementSetAttributeValue(live.application, key, kCFBooleanTrue) == .success
        else { throw BridgeError.unavailable }
    }

    public static func sessionID(_ window: DesktopWindow) throws -> String {
        let live = try WindowLookup.resolve(window)
        return try live.scanner.sessionID(AXTree.node(live.element))
    }

    public static func read(_ window: DesktopWindow) throws -> DesktopSnapshot {
        let live = try WindowLookup.resolve(window)
        let result = try live.scanner.read(AXTree.node(live.element))
        guard try sessionID(live.window) == result.sessionID else { throw BridgeError.changed }
        return DesktopSnapshot(
            window: live.window, sessionID: result.sessionID, messageID: result.messageID,
            text: result.text, editor: result.editor?.live)
    }

    public static func selection(_ window: DesktopWindow) throws -> String {
        let live = try WindowLookup.resolve(window)
        guard let control = live.application.element(kAXFocusedUIElementAttribute),
            let owner = control.element(kAXWindowAttribute), CFEqual(owner, live.element),
            (control.attribute(kAXSubroleAttribute) as? String) != "AXSecureTextField",
            let text = control.attribute(kAXSelectedTextAttribute) as? String,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw BridgeError.noSelection }
        return text
    }

    /// Global frame of the text input that has keyboard focus, without reading its content.
    public static func focusedEditor(pid: pid_t) -> CGRect? {
        guard trusted else { return nil }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.35)
        guard let control = application.element(kAXFocusedUIElementAttribute),
            let role = control.attribute(kAXRoleAttribute) as? String, ["AXTextArea", "AXTextField"].contains(role)
        else { return nil }
        return control.axFrame
    }

    public static func fill(_ text: String, into snapshot: DesktopSnapshot) throws {
        guard let old = snapshot.editor, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let current = try? read(snapshot.window), current.sessionID == snapshot.sessionID,
            current.messageID == snapshot.messageID,
            let editor = current.editor, CFEqual(editor, old),
            let live = try? WindowLookup.resolve(current.window),
            let owner = editor.element(kAXWindowAttribute), CFEqual(owner, live.element),
            (editor.attribute(kAXNumberOfCharactersAttribute) as? Int) == 0,
            (editor.attribute(kAXValueAttribute) as? String) == "",
            AXUIElementSetAttributeValue(editor, kAXValueAttribute as CFString, text as CFString) == .success
        else { throw BridgeError.unsafeInput }
    }
}
