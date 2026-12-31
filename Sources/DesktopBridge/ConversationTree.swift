import AppKit
import ApplicationServices
import CryptoKit

// Fetch AXValue only for a confirmed assistant descendant or a candidate editor.
// Neither titles, descriptions nor text are used to infer a message's author.
struct TreeNode {
    var role: String
    var markers: [String] = []
    var frame: CGRect?
    var document: String?
    var live: AXUIElement?
    var children: () throws -> [TreeNode] = { [] }
    var value: () -> String? = { nil }
    var writable: () -> Bool = { false }
    var characterCount: () -> Int? = { nil }
}

struct Reading {
    let sessionID: String
    let messageID: String
    let text: String
    let editor: TreeNode?
}

struct ConversationTree {
    let client: DesktopClient
    let bounds: CGRect

    private static let excludedRoles: Set<String> = [
        "AXButton", "AXToolbar", "AXMenu", "AXMenuBar", "AXTabGroup", "AXSecureTextField",
        "AXImage", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXComboBox", "AXSheet",
        "AXDialog", "AXTable", "AXOutline", "AXRow", "AXColumn", "AXTextArea", "AXTextField",
    ]
    private static let excluded = try! NSRegularExpression(
        pattern:
            #"(?i)(?:^|[-_: ])(?:user|human|sidebar|navigation|file|tree|terminal|diff|code|pre|monospace|mono|tool|tools|permission|approval|attachment|artifact|preview|editor|composer|command|console|output|toolbar|blockquote|dialog|menu|thinking|reasoning|axcode|axlandmarknavigation|axlandmarkcomplementary)(?:$|[-_: ])"#
    )
    private static let nonProse = try! NSRegularExpression(
        pattern:
            #"(?m)^\s*(?:[{}\[\]$#>+]|-{2,}|@@|\x60{3}|[\w.]+\s*\(.*\)\s*$|(?:let|const|var|func|import|export|def|from \S+ import|git|cd|ls|rm|swift|cargo|node|npm|npx|pnpm|yarn|python3?|pip3?|brew|sudo|curl|echo|cat|sh|zsh|bash|docker|make|touch|mkdir|chmod)\s)|(?:=>|==|:=|!=|\{\s*$|;\s*$)"#
    )

    private func excluded(_ node: TreeNode) -> Bool {
        Self.excludedRoles.contains(node.role) || node.markers.contains { Self.excluded.matchesAny($0) }
    }

    private func route(_ node: TreeNode) -> String? {
        // A product name, chat title or sidebar selection cannot identify a task.
        if node.role == "AXWebArea", let raw = node.document,
            let url = URL(string: raw), url.user == nil, url.password == nil, url.port == nil
        {
            let parts = url.pathComponents
            if parts.count == 3, parts[2].range(of: #"^[A-Za-z0-9_-]{8,128}$"#, options: .regularExpression) != nil {
                switch client {
                case .claude where url.scheme == "https" && url.host == "claude.ai" && parts[1] == "chat":
                    return "claude/chat/" + parts[2]
                case .codex where (url.scheme == "app" && url.host == "-") || url.scheme == "codex":
                    if ["local", "thread", "task"].contains(parts[1]) { return "codex/" + parts[1] + "/" + parts[2] }
                default: break
                }
            }
        }
        let prefix = client == .codex ? "codex-task-" : "claude-conversation-"
        return node.markers.first { marker in
            marker.hasPrefix(prefix)
                && marker.dropFirst(prefix.count).range(
                    of: #"^[0-9a-fA-F-]{32,36}$"#, options: .regularExpression
                ) != nil
        }
    }

    private func scope(_ root: TreeNode, inspectNested: Bool) throws -> (node: TreeNode, id: String) {
        var found: [(TreeNode, String)] = []
        var visited = 0
        func find(_ node: TreeNode, _ depth: Int, inside: Bool = false) throws {
            visited += 1
            guard depth < 64, visited <= 2000 else { throw BridgeError.ambiguous }
            if excluded(node) || node.role == "AXStaticText"
                || node.frame.map({ !$0.isEmpty && !$0.intersects(bounds) }) == true
            {
                return
            }
            let routeID = route(node)
            if inside && (node.role == "AXWebArea" || routeID != nil) { throw BridgeError.ambiguous }
            if let id = routeID, let frame = node.frame, frame.intersects(bounds) {
                found.append((node, Self.digest(id)))
                if !inspectNested { return }
            }
            for child in try node.children() { try find(child, depth + 1, inside: inside || routeID != nil) }
        }
        try find(root, 0)
        guard found.count == 1, let first = found.first else { throw BridgeError.ambiguous }
        return first
    }

    func sessionID(_ root: TreeNode) throws -> String { try scope(root, inspectNested: true).id }

    private func isAssistant(_ node: TreeNode) -> Bool {
        let allowed =
            client == .claude
            ? ["assistant-message", "claude-response", "font-claude-response"]
            : ["assistant-message", "assistant-turn", "agent-turn", "codex-assistant-message"]
        return ["AXGroup", "AXArticle", "AXListItem"].contains(node.role)
            && node.markers.contains { allowed.contains($0) }
    }

    private func isComposer(_ node: TreeNode) -> Bool {
        node.markers.contains(client == .codex ? "codex-composer" : "claude-composer")
    }

    // Whitelist the full composer shape. An unknown child could be an attachment,
    // chip or active tool, so even a writable text area alone is insufficient.
    private func editor(in composer: TreeNode) -> TreeNode? {
        guard let children = try? composer.children(), children.count == 1, let editor = children.first,
            editor.markers.contains(client == .codex ? "prompt-textarea" : "chat-input"),
            ["AXTextArea", "AXTextField"].contains(editor.role),
            editor.frame?.intersects(bounds) == true, editor.writable(),
            editor.characterCount() == 0, editor.value() == "",
            (try? editor.children().isEmpty) == true
        else { return nil }
        return editor
    }

    func read(_ root: TreeNode) throws -> Reading {
        // collect() below validates nested task boundaries while gathering candidates.
        let page = try scope(root, inspectNested: false)
        var composers: [TreeNode] = []
        var replies: [(TreeNode, [TreeNode])] = []
        var count = 0
        func collect(_ node: TreeNode, clip: CGRect, reply: Int?, depth: Int) throws {
            count += 1
            guard depth < 64, count <= 2400 else { throw BridgeError.ambiguous }
            if isComposer(node) {
                composers.append(node)
                return
            }
            guard !excluded(node) else { return }
            if let frame = node.frame, !frame.isEmpty, !frame.intersects(clip) { return }
            if depth > 0 && (node.role == "AXWebArea" || route(node) != nil) { throw BridgeError.ambiguous }
            if node.role == "AXStaticText" {
                if let reply, let frame = node.frame, !frame.isEmpty, frame.intersects(clip) {
                    replies[reply].1.append(node)
                }
                return
            }
            var next = reply
            if reply == nil && isAssistant(node) {
                next = replies.count
                replies.append((node, []))
            }
            var visible = clip
            if ["AXScrollArea", "AXWebArea"].contains(node.role), let frame = node.frame {
                visible = frame.intersection(clip)
                guard !visible.isEmpty else { return }
            }
            for child in try node.children() { try collect(child, clip: visible, reply: next, depth: depth + 1) }
        }
        try collect(page.node, clip: bounds, reply: nil, depth: 0)

        for (reply, nodes) in replies.reversed() {
            let body = nodes.compactMap { $0.value()?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !Self.nonProse.matchesAny($0) }
                .joined(separator: "\n")
            guard body.range(of: #"[A-Za-z]{2}"#, options: .regularExpression) != nil,
                body.lazy.filter({ $0.isLetter }).reduce(0, { $0 + ($1.isASCII ? 1 : -1) }) > 0
            else { continue }
            let key = reply.live.map { String(CFHash($0)) } ?? reply.markers.joined(separator: "/")
            return Reading(
                sessionID: page.id, messageID: Self.digest(page.id + ":" + key), text: body,
                editor: composers.count == 1 ? editor(in: composers[0]) : nil)
        }
        throw BridgeError.noAssistant
    }

    private static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }
}

extension NSRegularExpression {
    fileprivate func matchesAny(_ value: String) -> Bool {
        firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }
}
