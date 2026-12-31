import AppKit
import ApplicationServices

struct LiveWindow {
    let window: DesktopWindow
    let application: AXUIElement
    let element: AXUIElement
    var scanner: ConversationTree { ConversationTree(client: window.client, bounds: window.frame) }
}

enum WindowLookup {
    typealias Record = (window: DesktopWindow, ax: LiveWindow?)

    static func resolve(_ window: DesktopWindow) throws -> LiveWindow {
        guard DesktopAccess.trusted else { throw BridgeError.permission }
        let matches = records(window.client).filter { $0.window.id == window.id && $0.window.pid == window.pid }
        guard matches.count == 1, let live = matches.first?.ax, live.window.isFocused,
            !live.window.isMinimized
        else { throw BridgeError.changed }
        return live
    }

    // CG and AX both use global coordinates with the origin at the top left.
    // Match in both directions. Equal-sized stacked windows must not share a capture ID.
    static func uniqueMatch(_ frame: CGRect, axFrames: [CGRect], cgFrames: [CGRect]) -> Int? {
        func same(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1
                && abs(a.height - b.height) < 1
        }
        let indices = cgFrames.indices.filter { same(frame, cgFrames[$0]) }
        guard indices.count == 1, let index = indices.first,
            axFrames.filter({ same($0, cgFrames[index]) }).count == 1
        else { return nil }
        return index
    }

    static func records(_ client: DesktopClient) -> [Record] {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: client.bundleID)
        guard !apps.isEmpty else { return [] }
        let info =
            CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID) as? [[String: Any]] ?? []
        var output: [Record] = []
        for app in apps where !app.isTerminated {
            let pid = app.processIdentifier
            let prefix = "\(client.rawValue):\(pid):\(app.launchDate?.timeIntervalSince1970 ?? 0)"
            let cg: [(id: CGWindowID, frame: CGRect, name: String?)] = info.compactMap { entry in
                guard entry[kCGWindowOwnerPID as String] as? Int32 == pid,
                    entry[kCGWindowLayer as String] as? Int == 0,
                    let number = entry[kCGWindowNumber as String] as? CGWindowID,
                    let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                    let frame = CGRect(dictionaryRepresentation: dict), frame.width > 120, frame.height > 90
                else { return nil }
                return (number, frame, entry[kCGWindowName as String] as? String)
            }
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, 0.35)
            let ax: [(element: AXUIElement, frame: CGRect)] =
                DesktopAccess.trusted
                ? (application.attribute(kAXWindowsAttribute) as? [AXUIElement] ?? []).compactMap { element in
                    guard element.attribute(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                        let frame = element.axFrame, !frame.isEmpty
                    else { return nil }
                    return (element, frame)
                } : []
            if ax.isEmpty {
                for (i, item) in cg.enumerated() {
                    let window = DesktopWindow(
                        id: prefix + ":cg:\(item.id)", client: client, pid: pid,
                        windowID: item.id, frame: item.frame,
                        title: item.name ?? "\(client.name) · 窗口 \(i + 1)",
                        isMinimized: false, isFocused: app.isActive && i == 0)
                    output.append((window, nil))
                }
                continue
            }
            let focused = application.element(kAXFocusedWindowAttribute)
            for (i, item) in ax.enumerated() {
                let element = item.element
                let index = uniqueMatch(item.frame, axFrames: ax.map(\.frame), cgFrames: cg.map(\.frame))
                let number = index.map { cg[$0].id }
                let title = element.attribute(kAXTitleAttribute) as? String ?? ""
                let window = DesktopWindow(
                    id: prefix + ":ax:\(CFHash(element))", client: client, pid: pid,
                    windowID: number, frame: item.frame, title: title.isEmpty ? "\(client.name) · 窗口 \(i + 1)" : title,
                    isMinimized: app.isHidden || (element.attribute(kAXMinimizedAttribute) as? Bool ?? true),
                    isFocused: focused.map { CFEqual($0, element) } ?? false
                )
                output.append((window, LiveWindow(window: window, application: application, element: element)))
            }
        }
        return output
    }
}

extension AXUIElement {
    func attribute(_ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &result) == .success else { return nil }
        return result
    }

    func element(_ key: String) -> AXUIElement? {
        guard let object = attribute(key), CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return (object as! AXUIElement)
    }

    var axFrame: CGRect? {
        guard let raw = attribute("AXFrame") else { return nil }
        return Self.rect(raw)
    }

    static func rect(_ raw: CFTypeRef) -> CGRect? {
        guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var result = CGRect.zero
        guard AXValueGetValue(raw as! AXValue, .cgRect, &result) else { return nil }
        return result
    }
}
