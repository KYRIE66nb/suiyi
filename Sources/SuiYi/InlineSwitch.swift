import AppKit
import RegionKit

/// Selects how the chat below is shown. It sits in the header of the chat window and never takes the
/// keyboard, so the client keeps its cursor.
@MainActor
final class InlineSwitch {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
    }

    private final class Button: NSButton {
        let choice: InlineStyle

        init(_ choice: InlineStyle) {
            self.choice = choice
            super.init(frame: .zero)
            setButtonType(.radio)
            title = choice.short
            toolTip = "随译 · " + choice.title
            setAccessibilityLabel(choice.title)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { nil }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            let isOn = state == .on
            if isOn {
                NSColor(red: 0.015, green: 0.37, blue: 0.34, alpha: 1).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
            }
            let label = NSAttributedString(
                string: title,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: isOn ? NSColor.white : NSColor.secondaryLabelColor,
                ])
            let size = label.size()
            label.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
        }
    }

    private final class Plate: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let radius = bounds.height / 2 - 0.5
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            NSColor.controlBackgroundColor.setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.stroke()
        }
    }

    static let size = CGSize(width: 136, height: 24)

    let panel: NSPanel
    private let buttons = InlineStyle.allCases.map(Button.init)
    var choose: (InlineStyle) -> Void = { _ in }
    var style = InlineStyle.both {
        didSet { for button in buttons { button.state = button.choice == style ? .on : .off } }
    }
    /// In points of the chat window, or nil while there is no switch.
    private(set) var area: CGRect?

    init() {
        panel = Panel(
            contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.level = .normal
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
        let plate = Plate(frame: CGRect(origin: .zero, size: Self.size))
        panel.contentView = plate
        let width = (Self.size.width - 4) / CGFloat(buttons.count)
        for (i, button) in buttons.enumerated() {
            button.frame = CGRect(x: 2 + CGFloat(i) * width, y: 2, width: width, height: Self.size.height - 4)
            button.target = self
            button.action = #selector(press(_:))
            plate.addSubview(button)
        }
    }

    @objc private func press(_ sender: NSButton) {
        if let button = sender as? Button { choose(button.choice) }
    }

    /// Nothing is shown if the header has no blank space. The menu offers the same choices.
    func show(_ style: InlineStyle, on frame: PageFrame, over window: PageWindow) {
        guard let primary = NSScreen.screens.first,
            let space = frame.headerSpace(for: Self.size, y: 10, near: area?.minX)
        else { return hide() }
        area = CGRect(origin: CGPoint(x: space.x, y: 10), size: Self.size)
        if self.style != style || buttons.allSatisfy({ $0.state == .off }) { self.style = style }
        let name: NSAppearance.Name = space.isDark ? .darkAqua : .aqua
        if panel.appearance?.name != name { panel.appearance = NSAppearance(named: name) }
        let global = CGRect(
            x: window.frame.minX + space.x, y: window.frame.minY + 10, width: Self.size.width, height: Self.size.height)
        let target = Placement.appKit(global, primaryHeight: primary.frame.height)
        if panel.frame != target { panel.setFrame(target, display: true) }
        panel.order(.above, relativeTo: Int(window.id))
    }

    func hide() {
        area = nil
        if panel.isVisible { panel.orderOut(nil) }
    }
}
