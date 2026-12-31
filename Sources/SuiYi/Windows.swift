import AppKit
import SwiftUI

final class SidePanel: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .participatesInCycle]
        animationBehavior = .utilityWindow
        isMovableByWindowBackground = true
    }
}

final class FloatingBall: NSView {
    var open: () -> Void = {}
    var showMenu: () -> NSMenu = { NSMenu() }
    var unread = 0 { didSet { needsDisplay = true } }
    private var downAt = CGPoint.zero
    private var origin = CGPoint.zero
    private var dragging = false

    override func draw(_ dirtyRect: NSRect) {
        NSColor(red: 0.015, green: 0.37, blue: 0.34, alpha: 1).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let configuration = NSImage.SymbolConfiguration(paletteColors: [.white])
        NSImage(systemSymbolName: "character.bubble.fill", accessibilityDescription: "随译")?
            .withSymbolConfiguration(configuration)?.draw(in: bounds.insetBy(dx: 9, dy: 9))
        if unread > 0 {
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: CGRect(x: 25, y: 25, width: 17, height: 17)).fill()
            let count = unread > 9 ? "9+" : String(unread)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 10), .foregroundColor: NSColor.black,
            ]
            let size = count.size(withAttributes: attributes)
            count.draw(at: CGPoint(x: 33.5 - size.width / 2, y: 33.5 - size.height / 2), withAttributes: attributes)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        open()
        return true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        downAt = NSEvent.mouseLocation
        origin = window?.frame.origin ?? .zero
        dragging = false
    }
    override func mouseDragged(with event: NSEvent) {
        let point = NSEvent.mouseLocation
        let dx = point.x - downAt.x
        let dy = point.y - downAt.y
        if abs(dx) + abs(dy) > 3 { dragging = true }
        if dragging { window?.setFrameOrigin(CGPoint(x: origin.x + dx, y: origin.y + dy)) }
    }
    override func mouseUp(with event: NSEvent) {
        if !dragging {
            open()
            return
        }
        guard let window, let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        var frame = Placement.fitted(window.frame, to: screen)
        if frame.minX - screen.minX < 24 { frame.origin.x = screen.minX + 3 }
        if screen.maxX - frame.maxX < 24 { frame.origin.x = screen.maxX - frame.width - 3 }
        if frame.minY - screen.minY < 24 { frame.origin.y = screen.minY + 3 }
        if screen.maxY - frame.maxY < 24 { frame.origin.y = screen.maxY - frame.height - 3 }
        window.setFrameOrigin(frame.origin)
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: "ball")
    }
    override func rightMouseDown(with event: NSEvent) {
        NSMenu.popUpContextMenu(showMenu(), with: event, for: self)
    }
}

@MainActor
final class DesktopWindows: NSObject, NSWindowDelegate {
    let model: AppModel
    let panel: SidePanel
    let ball: SidePanel
    let button = FloatingBall(frame: NSRect(x: 0, y: 0, width: 42, height: 42))
    private var preferences: NSWindow?
    private var userCollapsed = false
    private var arranging = false

    init(model: AppModel, screen: CGRect) {
        self.model = model
        let rect = Self.restore(
            "panel",
            frame: CGRect(
                x: screen.maxX - 388, y: screen.midY - Placement.height(screen) / 2,
                width: 360, height: Placement.height(screen)))
        panel = SidePanel(frame: rect)
        let corner = Self.restore("ball", frame: CGRect(x: screen.maxX - 50, y: screen.midY, width: 42, height: 42))
        ball = SidePanel(frame: corner)
        super.init()
        panel.title = "随译"
        panel.delegate = self
        let content = NSHostingView(rootView: PanelView(model: model))
        content.sizingOptions = []
        panel.contentView = content
        panel.setFrame(rect, display: false)
        ball.title = "随译悬浮球"
        ball.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        ball.level = .floating
        ball.contentView = button
        button.toolTip = "随译 · 单击展开，右键查看更多"
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityLabel("展开随译")
        button.open = { [weak self] in self?.expand() }
        model.showPanel = { [weak self] write in
            self?.preferences?.close()
            self?.expand(writing: write)
        }
        model.hidePanel = { [weak self] in
            guard let self else { return }
            self.collapse(manual: NSApp.isActive && !self.model.locked)
        }
        model.place = { [weak self] frame in self?.dock(frame) }
        model.showSettings = { [weak self] page in self?.settings(page) }
        model.refreshLevel = { [weak self] in self?.updateLevel() }
        model.didTranslate = { [weak self] in
            guard let self else { return }
            self.button.unread = self.model.unread
        }
        model.beginArea = { [weak self] window in
            guard let self else { return }
            self.preferences?.orderOut(nil)
            self.panel.orderOut(nil)
            self.ball.orderOut(nil)
            self.model.areaPreview(window) { [weak self] in
                guard let self else { return }
                self.settings(.windows)
                if !self.model.collapsed { self.panel.orderFront(nil) } else { self.ball.orderFront(nil) }
                self.preferences?.makeKeyAndOrderFront(nil)
            }
        }
        updateLevel()
    }

    static func restore(_ name: String, frame: CGRect) -> CGRect {
        guard let saved = UserDefaults.standard.string(forKey: name) else { return frame }
        var next = NSRectFromString(saved)
        guard
            let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(CGPoint(x: next.midX, y: next.midY)) }
            )
        else { return frame }
        next.size = frame.size
        if name == "panel" { next.size.height = Placement.height(screen.visibleFrame) }
        return Placement.fitted(next, to: screen.visibleFrame)
    }

    func updateLevel() { panel.level = model.prefs.floating ? .floating : .normal }

    func dock(_ frame: CGRect) {
        guard !model.locked, !userCollapsed, let display = NSScreen.screens.first else { return }
        let target = Placement.appKit(frame, primaryHeight: display.frame.height)
        guard let rect = Placement.side(of: target, screens: NSScreen.screens.map(\.visibleFrame)) else {
            collapse(manual: false)
            return
        }
        arranging = true
        panel.setFrame(rect, display: false)
        arranging = false
        model.collapsed = false
        ball.orderOut(nil)
        panel.orderFrontRegardless()
    }

    func recover() {
        model.lastPlacement = nil
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let area = panel.screen?.visibleFrame ?? screen
        var rect = panel.frame
        rect.size.height = Placement.height(area)
        panel.setFrame(Placement.fitted(rect, to: area), display: true)
        ball.setFrame(Placement.fitted(ball.frame, to: ball.screen?.visibleFrame ?? screen), display: true)
    }

    func expand(writing: Bool = false) {
        guard !model.locked else { return }
        userCollapsed = false
        ball.orderOut(nil)
        model.collapsed = false
        model.unread = 0
        button.unread = 0
        if writing {
            model.pane = .write
            model.focusRequest += 1
        }
        if NSApp.isHidden { NSApp.unhide(nil) }
        if panel.isMiniaturized { panel.deminiaturize(nil) }
        recover()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        if !NSApp.isActive { panel.orderFrontRegardless() }
    }

    func collapse(manual: Bool) {
        if manual { userCollapsed = true }
        panel.orderOut(nil)
        model.collapsed = true
        button.unread = model.unread
        if model.locked {
            ball.orderOut(nil)
            preferences?.orderOut(nil)
        } else {
            ball.orderFrontRegardless()
        }
    }

    func settings(_ page: SettingsTab) {
        guard !model.locked, let screen = NSScreen.main else { return }
        model.settingsTab = page
        if preferences == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 510, height: min(screen.visibleFrame.height - 50, 640)),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "随译设置"
            window.hidesOnDeactivate = true
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.contentView = NSHostingView(rootView: SettingsView(model: model))
            window.delegate = self
            window.level = .floating
            window.center()
            preferences = window
        }
        NSApp.activate()
        preferences?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let closed = notification.object as? NSWindow, closed === preferences {
            model.preview = nil
            preferences = nil
        }
    }
    func windowDidMove(_ notification: Notification) {
        if !arranging, let window = notification.object as? NSWindow, window === panel {
            UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: "panel")
        }
    }
}
