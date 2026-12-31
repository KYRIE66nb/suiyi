import AppKit
import Carbon
import DesktopBridge
import Translation

@main
enum Launcher {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--save-coding-plan-test" {
            guard CommandLine.arguments.count == 2, Bundle.main.bundleIdentifier == "local.suiyi.desktop" else {
                exit(2)
            }
            do {
                try configureTrial()
                print("Coding Plan 测试配置已写入，钥匙串回读一致。仅限手动测试，未请求网络。")
            } catch {
                print(error.localizedDescription)
                exit(1)
            }
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    // Run inside the signed bundle so the GUI owns the same Keychain entry.
    @MainActor private static func configureTrial() throws {
        var buffer = [CChar](repeating: 0, count: 4096)
        defer {
            _ = buffer.withUnsafeMutableBytes { bytes in memset_s(bytes.baseAddress, bytes.count, 0, bytes.count) }
        }
        let capacity = buffer.count
        guard readpassphrase("BigModel Coding Plan API Key (hidden): ", &buffer, capacity, RPP_REQUIRE_TTY) != nil,
            let key = String(validatingUTF8: buffer), key.utf8.count < capacity - 1
        else { throw TranslationError.invalidKey }
        let model = AppModel()
        try model.saveCodingTrial(secret: key)
        guard AppModel().active == model.active else { throw TranslationError.invalidReply }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let model = AppModel()
    private var desktop: DesktopWindows!
    private lazy var inline = InlineMode(model: model)
    private var status: NSStatusItem!
    private var timer: Timer?
    private var monitor: Any?
    private lazy var shortcut = Shortcut { [weak self] in self?.write() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.main else {
            NSApp.terminate(nil)
            return
        }
        desktop = DesktopWindows(model: model, screen: screen.visibleFrame)
        desktop.button.showMenu = { [weak self] in self?.makeMenu() ?? NSMenu() }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "character.bubble", accessibilityDescription: "随译")
        status.button?.toolTip = "随译"
        status.menu = makeMenu()
        NSApp.mainMenu = applicationMenu()
        model.refreshHotkey = { [weak self] in self?.bind() }
        model.frontID = model.front?.processIdentifier
        bind()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.desktop.panel, self.desktop.panel.attachedSheet == nil else {
                return event
            }
            if (event.window?.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
            if event.keyCode == kVK_Escape {
                self.desktop.collapse(manual: true)
                return nil
            }
            if event.keyCode == kVK_Return || event.keyCode == kVK_ANSI_KeypadEnter,
                event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command
            {
                self.model.submit()
                return nil
            }
            return event
        }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self, selector: #selector(frontChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for name in [
            NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.willSleepNotification,
        ] {
            center.addObserver(self, selector: #selector(lock), name: name, object: nil)
        }
        for name in [
            NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification,
            NSWorkspace.didWakeNotification,
        ] {
            center.addObserver(self, selector: #selector(unlock), name: name, object: nil)
        }
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(lock), name: .init("com.apple.screenIsLocked"), object: nil)
        distributed.addObserver(
            self, selector: #selector(unlock), name: .init("com.apple.screenIsUnlocked"), object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(displayChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if !model.prefs.startHidden {
            // Translations appear in the chat itself, so the panel stays out of the way.
            if model.inlineClients.isEmpty { desktop.expand() } else { desktop.collapse(manual: true) }
        }
        inline.start()
        timer = Timer.scheduledTimer(withTimeInterval: 0.85, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // The one notification about unlocking may come before the session says so, or get lost.
                if self.model.locked { self.unlock() }
                self.model.foregroundChanged()
                await self.model.poll()
            }
        }
        timer?.tolerance = 0.1
        Task { await model.poll() }
    }

    private func bind() {
        if shortcut.set(model.prefs.shortcut) {
            model.shortcutError = nil
        } else {
            let error = "写作快捷键已被占用，请在偏好设置中改键。"
            model.shortcutError = error
            model.notice = error
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        desktop?.expand()
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldSaveSecureApplicationState(_ app: NSApplication) -> Bool { false }
    func applicationShouldRestoreSecureApplicationState(_ app: NSApplication) -> Bool { false }
    @objc private func frontChanged() { model.foregroundChanged() }
    @objc private func displayChanged() { desktop.recover() }
    @objc private func lock() { model.screenLocked(true) }
    @objc private func unlock() {
        // Without a password, the session is not locked while the display sleeps.
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
        if let state = CGSessionCopyCurrentDictionary() as? [String: Any],
            (state["CGSSessionScreenIsLocked"] as? Bool) == true
        {
            return
        }
        model.screenLocked(false)
        if model.collapsed && !model.prefs.startHidden { desktop.ball.orderFrontRegardless() }
    }

    private func applicationMenu() -> NSMenu {
        let menu = NSMenu()
        let primary = NSMenu()
        primary.addItem(withTitle: "退出随译", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = primary
        let edit = NSMenu(title: "编辑")
        for (label, selector, key) in [
            ("撤销", Selector(("undo:")), "z"), ("重做", Selector(("redo:")), "Z"),
            ("剪切", #selector(NSText.cut(_:)), "x"), ("复制", #selector(NSText.copy(_:)), "c"),
            ("粘贴", #selector(NSText.paste(_:)), "v"), ("全选", #selector(NSText.selectAll(_:)), "a"),
        ] { edit.addItem(withTitle: label, action: selector, keyEquivalent: key) }
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        return menu
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menuNeedsUpdate(menu)
        return menu
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            return item
        }
        _ = item("展开随译", #selector(open))
        _ = item("写英文   ⌥⇧" + model.prefs.shortcut, #selector(write))
        if model.testingOnly {
            _ = item("测试配置 · 未验证", #selector(settings))
        } else {
            _ = item(model.prefs.paused ? "恢复自动翻译" : "暂停自动翻译", #selector(pause))
        }
        for client in DesktopClient.allCases {
            let entry = item("在 \(client.name) 窗口内翻译", #selector(toggleInline(_:)))
            entry.representedObject = client.rawValue
            entry.state = model.inlineClients.contains(client) ? .on : .off
        }
        if !model.inlineClients.isEmpty {
            for style in InlineStyle.allCases {
                let entry = item(style.title, #selector(chooseStyle(_:)))
                entry.representedObject = style.rawValue
                entry.indentationLevel = 1
                entry.state = model.inlineStyle == style ? .on : .off
            }
        }
        menu.addItem(.separator())
        _ = item("跟随前台", #selector(unpin))
        for client in DesktopClient.allCases {
            let linked = model.selected[client] != nil && model.prefs.approved.contains(client)
            let entry = item((linked ? "固定 " : "连接 ") + client.name, #selector(choose(_:)))
            entry.representedObject = client.rawValue
            if model.prefs.pinned == client { entry.state = .on }
        }
        _ = item("找回悬浮球", #selector(findBall))
        menu.addItem(.separator())
        _ = item("设置…", #selector(settings))
        _ = item("退出随译", #selector(quit))
    }
    @objc private func open() { desktop.expand() }
    @objc private func write() {
        Task {
            if await model.prepareWriting() { desktop.expand(writing: true) }
        }
    }
    @objc private func pause() { model.togglePause() }
    @objc private func settings() { desktop.settings(.models) }
    @objc private func unpin() { model.pin(nil) }
    @objc private func choose(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let client = DesktopClient(rawValue: raw) else { return }
        if model.prefs.approved.contains(client), model.selected[client] != nil {
            model.pin(client)
        } else {
            desktop.settings(.windows)
        }
    }
    @objc private func toggleInline(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let client = DesktopClient(rawValue: raw) else { return }
        model.setInline(client, !model.inlineClients.contains(client))
    }
    @objc private func chooseStyle(_ sender: NSMenuItem) {
        if let style = (sender.representedObject as? String).flatMap(InlineStyle.init) { inline.choose(style) }
    }
    @objc private func findBall() {
        guard let area = NSScreen.main?.visibleFrame else { return }
        desktop.ball.setFrameOrigin(NSPoint(x: area.maxX - 52, y: area.midY))
        desktop.collapse(manual: true)
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
