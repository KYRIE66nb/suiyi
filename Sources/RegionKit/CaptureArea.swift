import ScreenCaptureKit

enum RegionError: Error, LocalizedError {
    case unsupported, permission, window, inactive, selection, occluded, changed, capture, noText, preview

    var errorDescription: String? {
        switch self {
        case .unsupported: return "区域识别需要 macOS 14.2 或更高版本，请使用手动翻译。"
        case .permission: return "尚未允许屏幕录制。可在系统设置中授权并重新打开随译，或手动粘贴。"
        case .window: return "找不到唯一的目标窗口，请重新选择可见的聊天窗口。"
        case .inactive: return "目标窗口不在前台，已停止区域识别。"
        case .selection: return "请在同一显示器的目标窗口内框选一段完整回复。"
        case .occluded: return "回复区被遮挡，请移开遮挡窗口后重新框选。"
        case .changed: return "窗口、会话或文字布局发生变化，请重新框选。"
        case .capture: return "无法捕获选定区域，请检查权限或手动粘贴。"
        case .noText: return "没有识别到文字，请重新框选或手动粘贴。"
        case .preview: return "无法确认这段文字的角色，请重新框选后逐次确认。"
        }
    }
}

struct WindowIdentity: Equatable {
    let pid: pid_t
    let id: CGWindowID
    let frame: CGRect
    // Detect a changed title without retaining the conversation name.
    let titleHash: Int?
    let bundle: String

    var role: String { bundle == "com.openai.codex" ? "Codex" : "Claude" }

    static func choose(_ windows: [Self], pid: pid_t, id: CGWindowID?, frame: CGRect) throws -> Self {
        let matches = windows.filter {
            $0.pid == pid && (id == nil || id == $0.id) && $0.frame == frame
                && ["com.openai.codex", "com.anthropic.claudefordesktop"].contains($0.bundle)
        }
        guard matches.count == 1, let match = matches.first else { throw RegionError.window }
        return match
    }

    static func permits(pid: pid_t, front: pid_t?, caller: pid_t, continuous: Bool) -> Bool {
        front == pid || (!continuous && front == caller)
    }
}

enum CaptureArea {
    static func drag(from a: CGPoint, to b: CGPoint, size: CGSize) throws -> CGRect {
        let left = ceil(min(a.x, b.x))
        let top = ceil(min(a.y, b.y))
        let width = floor(max(a.x, b.x)) - left
        let height = floor(max(a.y, b.y)) - top
        let rect = CGRect(x: left, y: top, width: width, height: height)
        guard width >= 32, height >= 14, CGRect(origin: .zero, size: size).contains(rect) else {
            throw RegionError.selection
        }
        return rect
    }

    // All coordinates are in points, from the top left. The system ignores
    // sourceRect on a desktop-independent single-window filter, so use a
    // display filter containing only this window and no children instead.
    static func configuration(rect: CGRect, window: CGRect, display: CGRect, scale: CGFloat) throws
        -> SCStreamConfiguration
    {
        guard #available(macOS 14.2, *) else { throw RegionError.unsupported }
        let area = rect.offsetBy(dx: window.minX, dy: window.minY)
        guard !area.isEmpty, window.contains(area), display.contains(area), scale > 0,
            area.width * area.height * scale * scale <= 24_000_000
        else {
            throw RegionError.selection
        }
        let config = SCStreamConfiguration()
        config.sourceRect = area.offsetBy(dx: -display.minX, dy: -display.minY)
        config.width = Int((area.width * scale).rounded())
        config.height = Int((area.height * scale).rounded())
        config.showsCursor = false
        config.includeChildWindows = false
        config.ignoreShadowsDisplay = true
        return config
    }
}

extension CaptureArea {
    static func appKitFrame(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func checkVisibility(of area: CGRect, above: [[String: Any]]?) throws {
        guard let above else { throw RegionError.window }
        for row in above {
            guard let alpha = row[kCGWindowAlpha as String] as? NSNumber else { throw RegionError.window }
            if alpha.doubleValue == 0 { continue }
            guard let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: bounds)
            else { throw RegionError.window }
            guard !rect.intersects(area) else { throw RegionError.occluded }
        }
    }
}
