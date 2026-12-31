import AppKit
import DesktopBridge
import RegionKit
import Translation

extension DesktopSnapshot {
    var conversation: Conversation {
        Conversation(client: window.client.rawValue, window: window.id, session: sessionID)
    }
}

struct FrontApp {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    static func current() -> FrontApp? {
        NSWorkspace.shared.frontmostApplication.map {
            FrontApp(processIdentifier: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier)
        }
    }
}

protocol DesktopReading: Actor {
    func windows(_ client: DesktopClient) -> [DesktopWindow]
    func read(_ window: DesktopWindow) throws -> DesktopSnapshot
    func session(_ window: DesktopWindow) throws -> String
    func selection(_ window: DesktopWindow) throws -> String
}

actor AccessQueue: DesktopReading {
    func windows(_ client: DesktopClient) -> [DesktopWindow] { DesktopAccess.windows(client) }
    func read(_ window: DesktopWindow) throws -> DesktopSnapshot { try DesktopAccess.read(window) }
    func session(_ window: DesktopWindow) throws -> String { try DesktopAccess.sessionID(window) }
    func selection(_ window: DesktopWindow) throws -> String { try DesktopAccess.selection(window) }
}

struct RegionLink {
    let window: DesktopWindow
    let selection: RegionSelection
    let session: String
    var conversation: Conversation {
        Conversation(client: window.client.rawValue, window: window.id, session: session)
    }
}

struct Preview {
    let window: DesktopWindow
    var text: String
    var snapshot: DesktopSnapshot?
    var area: RegionLink?
    var warning: String?
    var source: String
}

enum WindowChoice {
    static func match(_ windows: [DesktopWindow], prior: DesktopWindow?, allowRestore: Bool) -> DesktopWindow? {
        if let prior, windows.contains(where: { $0.pid == prior.pid }) {
            let matches = windows.filter { $0.id == prior.id && $0.pid == prior.pid }
            return matches.count == 1 ? matches[0] : nil
        }
        return allowRestore && windows.count == 1 ? windows.first : nil
    }
}

@MainActor
extension AppModel {
    var front: FrontApp? { foreground() }
    var foregroundClient: DesktopClient? {
        DesktopClient.allCases.first { $0.bundleID == front?.bundleIdentifier }
    }
    var canAutoRead: Bool {
        guard !locked, !testingOnly, !prefs.paused, let client = foregroundClient, prefs.clients.contains(client),
            !inlineClients.contains(client), prefs.pinned == nil || prefs.pinned == client
        else { return false }
        return prefs.approved.contains(client) || region?.window.client == client
    }
    var title: String {
        if prefs.paused { return "已暂停" }
        if region != nil { return "区域识别" }
        if let snapshot { return (prefs.pinned == nil ? "跟随 " : "固定 ") + snapshot.window.client.name }
        return "手动模式"
    }

    func refreshWindows(_ client: DesktopClient) async {
        let found = await bridge.windows(client)
        guard prefs.clients.contains(client) else { return }
        windows[client] = found
        if let match = WindowChoice.match(found, prior: selected[client], allowRestore: prefs.approved.contains(client))
        {
            selected[client] = match
        }
    }

    func select(_ window: DesktopWindow) {
        resetConnection(window.client)
        selected[window.client] = window
    }

    func resetConnection(_ client: DesktopClient) {
        observing = UUID()
        selectionJob?.cancel()
        if inspecting { reader.cancel() }
        inspecting = false
        prefs.approved.remove(client)
        selected[client] = nil
        preview = nil
        linkMessage = nil
        if region?.window.client == client { stopRegion() }
        if book.target.client == client.rawValue { switchPage(.manual) }
    }

    func pin(_ client: DesktopClient?) {
        observing = UUID()
        prefs.pinned = client
        if let client, book.target.client != client.rawValue {
            stopRegion()
            switchPage(.manual)
        }
    }

    func foregroundChanged() {
        let next = front?.processIdentifier
        guard frontID != next else { return }
        frontID = next
        observing = UUID()
        if next == getpid() { return }
        if book.target != .manual, foregroundClient?.rawValue != book.target.client {
            switchPage(.manual)
            hidePanel()
            lastPlacement = nil
        }
        if !prefs.clients.isEmpty && !locked {
            // Never display the previous session while rechecking the target.
            if snapshot != nil || book.target != .manual {
                // Keep the confirmed page's pending requests until its identity
                // is rechecked. switchPage discards them if the session changed.
                snapshot = nil
                hidePanel()
                lastPlacement = nil
            }
            if let region, region.window.pid != next { stopRegion() }
        }
        // Finder and Dock can briefly take focus during launch or reopening.
        // Only a followed conversation needs to be concealed on loss of focus.
        if canAutoRead {
            Task { await poll() }
        } else {
            switchPage(.manual)
        }
    }

    func screenLocked(_ value: Bool) {
        locked = value
        observing = UUID()
        invalidate()
        selectionJob?.cancel()
        reader.cancel()
        preview = nil
        inspecting = false
        snapshot = nil
        stopRegion()
        lastPlacement = nil
        if value {
            hidePanel()
        } else {
            frontID = nil
            foregroundChanged()
        }
    }

    func matchesTarget(_ row: Paragraph) async -> Bool {
        let target = book.target
        guard let client = foregroundClient, let window = selected[client], client.rawValue == target.client,
            window.id == target.window, window.pid == front?.processIdentifier
        else { return false }
        if region != nil { return (try? await bridge.session(window)) == target.session }
        guard let latest = try? await bridge.read(window) else { return false }
        return latest.conversation == target && latest.messageID == row.messageID && latest.text == row.english
    }

    // A global shortcut can beat the next poll after a tab or task switch.
    // Resolve the original foreground window before activating our own panel.
    func prepareWriting() async -> Bool {
        foregroundChanged()
        let pid = front?.processIdentifier
        if pid == getpid() { return !locked }
        guard canAutoRead, let client = foregroundClient, let window = selected[client],
            window.pid == pid
        else {
            switchPage(.manual)
            return !locked
        }
        let token = observing
        let session = try? await bridge.session(window)
        guard !locked, token == observing, pid == front?.processIdentifier, canAutoRead else { return false }
        guard let session else {
            switchPage(.manual)
            return true
        }
        let target = Conversation(client: client.rawValue, window: window.id, session: session)
        if let region, region.conversation != target { stopRegion() }
        switchPage(target)
        return true
    }

    func poll() async {
        guard canAutoRead, let client = foregroundClient, let pid = front?.processIdentifier,
            !polling, !inspecting
        else { return }
        polling = true
        defer { polling = false }
        let token = observing
        let list = await bridge.windows(client)
        guard token == observing, canAutoRead, front?.processIdentifier == pid else { return }
        guard
            let window = WindowChoice.match(
                list, prior: selected[client], allowRestore: prefs.approved.contains(client)),
            window.pid == pid, !window.isMinimized, window.isFocused
        else {
            suspendTarget("请选中前台聊天窗口。多个窗口或窗口已变更时需要重新点选。")
            return
        }
        if selected[client] != window { selected[client] = window }
        do {
            if let link = region, link.window.client == client {
                guard link.window.id == window.id, link.window.frame == window.frame,
                    try await bridge.session(window) == link.session
                else {
                    suspendTarget("会话或布局变化，请重新框选。")
                    return
                }
                guard token == observing, canAutoRead else { return }
                if let result = try await reader.read(link.selection, continuous: true) {
                    guard token == observing, canAutoRead else { return }
                    guard result.canFollow, result.warning == nil, !TextSafety.isSensitive(result.text),
                        try await bridge.session(window) == link.session
                    else {
                        suspendTarget(result.warning ?? "区域内容或会话无法确认，请重新框选。")
                        return
                    }
                    guard token == observing, canAutoRead else { return }
                    switchPage(link.conversation)
                    receiveAuto(message: "region", text: result.text)
                } else if token == observing {
                    resumePendingRead(message: "region")
                }
            } else {
                let value = try await bridge.read(window)
                guard token == observing, canAutoRead, front?.processIdentifier == pid else { return }
                switchPage(value.conversation)
                if snapshot != value { snapshot = value }
                receiveAuto(message: value.messageID, text: value.text)
            }
            if linkMessage != nil { linkMessage = nil }
            if lastPlacement != window.frame {
                lastPlacement = window.frame
                pane = .read
                place(window.frame)
            }
        } catch {
            if token == observing { suspendTarget(error.localizedDescription) }
        }
    }

    func suspendTarget(_ message: String) {
        stopRegion()
        if linkMessage != message { linkMessage = message }
        if book.target != .manual || snapshot != nil {
            switchPage(.manual)
            snapshot = nil
            lastPlacement = nil
            hidePanel()
        }
    }

    func resumePendingRead(message: String) {
        guard let pending = book.current.pendingRead, pending.service == serviceVersion,
            prefs.readMode != .onDemand, reads[pending.row] == nil,
            book.current.rows.contains(where: { $0.id == pending.row && $0.messageID == message && $0.chinese == nil }),
            let ticket = book.retry(pending.row)
        else { return }
        translate(ticket, automatic: true)
    }

    func receiveAuto(message: String, text: String) {
        guard let ticket = book.receive(id: message, text: text) else {
            resumePendingRead(message: message)
            return
        }
        book.current.pendingRead = nil
        if let old = autoRow {
            reads.removeValue(forKey: old)?.cancel()
            translating.remove(old)
            autoRow = nil
        }
        if TextSafety.isSensitive(text) {
            notice = TranslationError.sensitive.localizedDescription
            if region != nil { stopRegion() }
        } else if prefs.readMode != .onDemand {
            translate(ticket, automatic: true)
        }
    }

    func inspect(_ window: DesktopWindow, selection: Bool = false) {
        preview = nil
        inspecting = true
        linkMessage = nil
        selectionJob?.cancel()
        selectionJob = Task {
            defer { if !Task.isCancelled { inspecting = false } }
            do {
                if selection {
                    let text = try await bridge.selection(window)
                    guard !Task.isCancelled, !locked else { return }
                    preview = Preview(window: window, text: text, source: "系统选区")
                } else {
                    let value = try await bridge.read(window)
                    guard !Task.isCancelled, !locked else { return }
                    preview = Preview(window: window, text: value.text, snapshot: value, source: "辅助功能")
                }
            } catch { if !Task.isCancelled { linkMessage = error.localizedDescription } }
        }
    }

    func stopRegion() {
        if let link = region {
            prefs.approved.remove(link.window.client)
            region = nil
            reader.cancel()
        }
    }

    func areaPreview(_ window: DesktopWindow, restore: @escaping () -> Void) {
        stopRegion()
        observing = UUID()
        preview = nil
        inspecting = true
        linkMessage = nil
        selectionJob?.cancel()
        selectionJob = Task {
            defer {
                if !Task.isCancelled { inspecting = false }
                if !locked && !Task.isCancelled { restore() }
            }
            do {
                let before = try? await bridge.session(window)
                try Task.checkCancellation()
                let selection = try await reader.select(pid: window.pid, windowID: window.windowID, frame: window.frame)
                guard !Task.isCancelled, !locked, let result = try await reader.read(selection) else { return }
                let after = try? await bridge.session(window)
                guard !Task.isCancelled, !locked else { return }
                let valid = result.canFollow && result.warning == nil && before != nil && before == after
                let area = valid ? before.map { RegionLink(window: window, selection: selection, session: $0) } : nil
                preview = Preview(
                    window: window, text: result.text, area: area,
                    warning: result.warning ?? (valid ? nil : "未确认会话标识，仅可逐次确认。"),
                    source: "区域识别 · \(Int(result.confidence * 100))%")
            } catch { if !Task.isCancelled { linkMessage = error.localizedDescription } }
        }
    }

    func usePreview(follow: Bool) {
        guard let value = preview, !TextSafety.isSensitive(value.text), !locked else { return }
        if follow {
            guard value.snapshot != nil || value.area != nil, active != nil, !testingOnly else { return }
            stopRegion()
            if let area = value.area {
                snapshot = nil
                region = area
                prefs.approved.remove(area.window.client)
                switchPage(area.conversation)
            } else if let snap = value.snapshot {
                prefs.approved.insert(snap.window.client)
                switchPage(snap.conversation)
                snapshot = snap
            }
            if prefs.pinned != nil { pin(value.window.client) }
            prefs.paused = false
        } else {
            switchPage(.manual)
        }
        let id = follow ? value.snapshot?.messageID ?? "region" : UUID().uuidString
        if follow {
            receiveAuto(message: id, text: value.text)
            notice = "已确认预览。回到 " + value.window.client.name + " 后跟随当前回复。"
        } else if let ticket = book.receive(id: id, text: value.text), prefs.readMode != .onDemand {
            translate(ticket)
        }
        preview = nil
        pane = .read
        showPanel(false)
    }
}
