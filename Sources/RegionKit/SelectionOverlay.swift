import AppKit

@MainActor
final class SelectionOverlay: NSPanel {
    private var finish: ((Result<CGRect, Error>) -> Void)?
    override var canBecomeKey: Bool { true }

    init(target: CGRect) throws {
        guard let primary = NSScreen.screens.first else { throw RegionError.window }
        let frame = CaptureArea.appKitFrame(target, primaryHeight: primary.frame.height)
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let overlay = SelectionView(frame: CGRect(origin: .zero, size: frame.size))
        overlay.didSelect = { [weak self] rect in self?.end(rect) }
        contentView = overlay
        setFrame(frame, display: false)
        guard self.frame == frame else { throw RegionError.changed }
    }

    func begin() async throws -> CGRect {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                finish = { continuation.resume(with: $0) }
                makeKeyAndOrderFront(nil)
                makeFirstResponder(contentView)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelOperation(nil) }
        }
    }

    override func cancelOperation(_ sender: Any?) { end(.failure(CancellationError())) }

    override func resignKey() {
        super.resignKey()
        cancelOperation(nil)
    }

    private func end(_ result: Result<CGRect, Error>) {
        guard let callback = finish else { return }
        finish = nil
        orderOut(nil)
        callback(result)
    }
}

private final class SelectionView: NSView {
    var didSelect: ((Result<CGRect, Error>) -> Void)?
    private var start: CGPoint?
    private var selection: CGRect?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        selection = try? CaptureArea.drag(
            from: start, to: convert(event.locationInWindow, from: nil), size: bounds.size)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start else { return }
        let point = convert(event.locationInWindow, from: nil)
        didSelect?(Result { try CaptureArea.drag(from: start, to: point, size: bounds.size) })
    }

    override func rightMouseDown(with event: NSEvent) { window?.cancelOperation(nil) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { window?.cancelOperation(nil) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.32).setFill()
        bounds.fill(using: .copy)
        let tint = NSColor.systemMint
        tint.setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1)).stroke()
        if let selection {
            NSColor.clear.setFill()
            selection.fill(using: .copy)
            let border = NSBezierPath(rect: selection)
            border.lineWidth = 2
            border.stroke()
        } else if start == nil {
            let title = "框选助手标题和一段英文回复    ·    Esc 取消" as NSString
            let style: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 14, weight: .medium),
                .foregroundColor: NSColor.white,
            ]
            let size = title.size(withAttributes: style)
            let position = NSPoint(x: bounds.midX - size.width / 2, y: 28)
            NSColor.black.withAlphaComponent(0.8).setFill()
            NSBezierPath(
                roundedRect: CGRect(origin: position, size: size).insetBy(dx: -14, dy: -9),
                xRadius: 10, yRadius: 10
            ).fill()
            title.draw(at: position, withAttributes: style)
        }
    }
}
