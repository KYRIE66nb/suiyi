import SwiftUI
import XCTest

@testable import SuiYi

final class InterfaceTests: XCTestCase {
    @MainActor func testManualLaunchSurvivesFinderAndDockFocusChanges() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        var front = FrontApp(processIdentifier: getpid(), bundleIdentifier: "local.suiyi.desktop")
        let model = AppModel(defaults: nil, foreground: { front })
        let windows = DesktopWindows(model: model, screen: screen.visibleFrame)
        defer {
            windows.ball.close()
            windows.panel.close()
        }
        windows.expand()
        model.foregroundChanged()
        front = FrontApp(processIdentifier: 300, bundleIdentifier: "com.apple.finder")
        model.foregroundChanged()
        XCTAssertTrue(windows.panel.isVisible)
        XCTAssertFalse(windows.ball.isVisible)
        XCTAssertFalse(windows.panel.isKind(of: NSPanel.self))
        windows.collapse(manual: true)
        windows.panel.setFrameOrigin(CGPoint(x: -20000, y: -20000))
        windows.expand()
        XCTAssertTrue(windows.panel.isVisible)
        XCTAssertTrue(NSScreen.screens.contains { $0.visibleFrame.contains(windows.panel.frame) })
        XCTAssertFalse(windows.ball.isVisible)
    }

    @MainActor func testBallCanRestoreThePanelAndRespectsLock() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let model = AppModel(defaults: nil)
        let windows = DesktopWindows(model: model, screen: screen.visibleFrame)
        defer {
            windows.ball.close()
            windows.panel.close()
        }
        windows.collapse(manual: true)
        XCTAssertTrue(windows.ball.isVisible)
        XCTAssertTrue(model.collapsed)
        XCTAssertTrue(windows.button.accessibilityPerformPress())
        XCTAssertTrue(windows.panel.isVisible)
        XCTAssertFalse(windows.ball.isVisible)
        XCTAssertFalse(model.collapsed)
        windows.collapse(manual: true)
        XCTAssertTrue(windows.button.accessibilityPerformPress())
        XCTAssertTrue(windows.panel.isVisible)
        model.screenLocked(true)
        windows.expand(writing: true)
        XCTAssertFalse(windows.panel.isVisible)
        XCTAssertFalse(windows.ball.isVisible)
    }

    @MainActor func testManualTestPanelAfterRelaunchWithSavedPreferences() async throws {
        _ = NSApplication.shared
        let suite = "SuiYiTest-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let setup = AppModel(defaults: defaults)
        let trial = try ProfileEdit(profile: .codingPlan).preparedForSave(testOnly: true, existing: [])
        setup.prefs.profiles = [trial]
        setup.activate(trial)
        let reopened = AppModel(defaults: defaults)
        XCTAssertTrue(reopened.testingOnly)
        XCTAssertEqual(reopened.active?.id, trial.id)
        XCTAssertFalse(reopened.canAutoRead)
        let panel = SidePanel(frame: CGRect(x: 0, y: 0, width: 360, height: 640))
        defer { panel.close() }
        let view = NSHostingView(rootView: PanelView(model: reopened))
        view.sizingOptions = []
        panel.contentView = view
        try await capture(panel, name: "trial")
        XCTAssertTrue(editors(view).contains { $0.isEditable && $0.visibleRect.width > 180 })
    }

    @MainActor func testPanelsFitCompactWindowAndRenderEditors() async throws {
        _ = NSApplication.shared
        let model = AppModel(defaults: nil)
        let panel = SidePanel(frame: CGRect(x: 0, y: 0, width: 360, height: 685))
        let view = NSHostingView(rootView: PanelView(model: model))
        view.sizingOptions = []
        panel.contentView = view
        try await capture(panel, name: "reading")
        XCTAssertEqual(view.frame.width, 360, accuracy: 1)
        XCTAssertTrue(editors(view).contains { $0.isEditable && $0.visibleRect.width > 180 })
        model.pane = .write
        try await capture(panel, name: "writing")
        XCTAssertGreaterThanOrEqual(editors(view).filter { $0.isEditable }.count, 2)
        panel.setContentSize(NSSize(width: 360, height: 510))
        panel.appearance = NSAppearance(named: .darkAqua)
        model.sourceChanged("只解释，别修改文件。", composing: false)
        model.book.current.draft.install("Just explain. Don't change any files.", note: nil)
        try await capture(panel, name: "compact")
        XCTAssertEqual(view.frame.width, 360, accuracy: 1)
        XCTAssertTrue(model.canCopy)
        XCTAssertFalse(model.canFill)
        panel.close()
    }

    @MainActor func testSettingsRendersWithoutPermissions() async throws {
        _ = NSApplication.shared
        let model = AppModel(defaults: nil)
        let panel = SidePanel(frame: CGRect(x: 0, y: 0, width: 510, height: 640))
        let view = NSHostingView(rootView: SettingsView(model: model))
        view.sizingOptions = []
        panel.contentView = view
        for tab in SettingsTab.allCases {
            model.settingsTab = tab
            try await capture(panel, name: "settings-" + tab.rawValue)
            XCTAssertNil(model.active)
            XCTAssertTrue(model.prefs.clients.isEmpty)
        }
        panel.close()
    }

    @MainActor private func editors(_ view: NSView) -> [NSTextView] {
        if let text = view as? NSTextView { return [text] }
        return view.subviews.flatMap { editors($0) }
    }

    @MainActor private func capture(_ panel: NSWindow, name: String) async throws {
        let view = try XCTUnwrap(panel.contentView)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(130))
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        XCTAssertGreaterThanOrEqual(bitmap.pixelsWide, Int(view.bounds.width))
        if let location = ProcessInfo.processInfo.environment["SUIYI_RENDER_DIR"] {
            let output = URL(fileURLWithPath: location).appendingPathComponent(name + ".png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: output)
        }
    }
}
