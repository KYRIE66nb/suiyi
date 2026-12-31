import AppKit
import ScreenCaptureKit

public struct RegionSelection: Sendable {
    let identity: WindowIdentity
    public var pid: pid_t { identity.pid }
    public var windowID: CGWindowID { identity.id }
    public var frame: CGRect { identity.frame }
    /// Top-left origin, in points relative to the selected window.
    public let rect: CGRect
    let displayID: CGDirectDisplayID
    let screen: CGRect
    let token: UUID

    var globalRect: CGRect { rect.offsetBy(dx: frame.minX, dy: frame.minY) }
}

@MainActor
public final class RegionReader {
    private var token: UUID?
    private var overlay: SelectionOverlay?
    private var reading: UUID?
    private var preview: RegionAnalysis?
    private var previous: LocalOCR?

    public init() {}
    public nonisolated static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }
    @discardableResult public static func requestPermission() -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        return CGRequestScreenCaptureAccess()
    }

    public func cancel() {
        token = nil
        overlay?.cancelOperation(nil)
        overlay = nil
        preview = nil
        previous = nil
    }

    public func select(pid: pid_t, windowID: CGWindowID?, frame: CGRect) async throws -> RegionSelection {
        cancel()
        let next = UUID()
        token = next
        let snapshot = try await visibleWindows(next, pid: pid)
        let candidates = snapshot.windows.filter { window in
            window.owningApplication?.processID == pid && window.frame == frame
                && (windowID == nil || window.windowID == windowID)
        }
        let identity = try WindowIdentity.choose(
            candidates.compactMap(Self.identify),
            pid: pid, id: windowID, frame: frame)
        let mask = try SelectionOverlay(target: frame)
        overlay = mask
        defer { if token == next { overlay = nil } }
        let rect = try await mask.begin()
        let refreshed = try await visibleWindows(next, pid: pid)
        let global = rect.offsetBy(dx: frame.minX, dy: frame.minY)
        let displays = refreshed.displays.filter { $0.frame.contains(global) }
        guard displays.count == 1, let display = displays.first else { throw RegionError.selection }
        let selection = RegionSelection(
            identity: identity, rect: rect, displayID: display.displayID,
            screen: display.frame, token: next)
        _ = try validate(selection, in: refreshed)
        return selection
    }

    /// The caller must obtain user confirmation and independently verify
    /// conversation identity before requesting any continuous reads.
    public func read(_ selection: RegionSelection, continuous: Bool = false) async throws -> RegionResult? {
        try check(selection.token, pid: selection.pid, continuous: continuous)
        guard reading != selection.token else { return nil }
        if continuous && preview?.result.canFollow != true { throw RegionError.preview }
        reading = selection.token
        defer { if reading == selection.token { reading = nil } }
        do {
            let image = try await capture(selection, continuous: continuous)
            try check(selection.token, pid: selection.pid, continuous: continuous)
            let previousDigest = previous?.digest
            let frame = try await Task.detached(priority: .userInitiated) {
                try LocalOCR.recognize(image, previous: previousDigest, expected: selection.identity.role)
            }.value
            try check(selection.token, pid: selection.pid, continuous: continuous)
            guard let frame else { return nil }
            let latest = try await visibleWindows(selection.token, pid: selection.pid, continuous: continuous)
            _ = try validate(selection, in: latest)
            if continuous, let preview {
                try frame.analysis.verifyLayout(against: preview)
            } else {
                preview = frame.analysis
            }
            previous = frame
            if !frame.analysis.result.canFollow { preview = nil }
            return frame.analysis.result
        } catch RegionError.inactive where continuous && NSApp.isActive {
            // Moving into our own writing panel pauses the reading session.
            return nil
        } catch {
            if token == selection.token { cancel() }
            if error is CancellationError || error is RegionError { throw error }
            throw RegionError.capture
        }
    }

    private func capture(_ selection: RegionSelection, continuous: Bool) async throws -> CGImage {
        guard #available(macOS 14.2, *) else { throw RegionError.unsupported }
        let content = try await visibleWindows(selection.token, pid: selection.pid, continuous: continuous)
        let (window, display) = try validate(selection, in: content)
        let filter = SCContentFilter(display: display, including: [window])
        filter.includeMenuBar = false
        let config = try CaptureArea.configuration(
            rect: selection.rect, window: window.frame,
            display: display.frame, scale: CGFloat(filter.pointPixelScale))
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard image.width == config.width, image.height == config.height else { throw RegionError.capture }
        return image
    }

    private func check(_ current: UUID, pid: pid_t, continuous: Bool) throws {
        try Task.checkCancellation()
        guard token == current else { throw CancellationError() }
        guard #available(macOS 14.2, *) else { throw RegionError.unsupported }
        guard Self.hasPermission else { throw RegionError.permission }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard WindowIdentity.permits(pid: pid, front: front, caller: getpid(), continuous: continuous) else {
            throw RegionError.inactive
        }
    }

    private func visibleWindows(_ current: UUID, pid: pid_t, continuous: Bool = false) async throws
        -> SCShareableContent
    {
        try check(current, pid: pid, continuous: continuous)
        let snapshot: SCShareableContent
        do {
            snapshot = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            throw RegionError.capture
        }
        try check(current, pid: pid, continuous: continuous)
        return snapshot
    }

    private static func identify(_ window: SCWindow) -> WindowIdentity? {
        guard window.isOnScreen, window.windowLayer == 0, let owner = window.owningApplication else { return nil }
        return WindowIdentity(
            pid: owner.processID, id: window.windowID, frame: window.frame,
            titleHash: window.title?.hashValue, bundle: owner.bundleIdentifier)
    }

    private func validate(_ selection: RegionSelection, in content: SCShareableContent) throws -> (SCWindow, SCDisplay)
    {
        guard let window = content.windows.first(where: { $0.windowID == selection.windowID }),
            Self.identify(window) == selection.identity,
            let display = content.displays.first(where: { $0.displayID == selection.displayID }),
            display.frame == selection.screen
        else { throw RegionError.changed }
        let rows =
            CGWindowListCopyWindowInfo(
                [.optionOnScreenAboveWindow, .excludeDesktopElements],
                window.windowID) as? [[String: Any]]
        try CaptureArea.checkVisibility(of: selection.globalRect, above: rows)
        return (window, display)
    }
}
