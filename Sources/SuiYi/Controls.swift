import AppKit
import SwiftUI

extension Color {
    static let ink = Color(
        nsColor: NSColor(name: nil) { appear in
            appear.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(red: 0.44, green: 0.86, blue: 0.79, alpha: 1)
                : NSColor(red: 0.015, green: 0.39, blue: 0.35, alpha: 1)
        })
    static let jade = Color(red: 0.025, green: 0.41, blue: 0.37)
    static let sheet = Color(nsColor: .textBackgroundColor)
    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let rule = Color.primary.opacity(0.11)
}

struct Brand: View {
    var size: CGFloat = 27
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [.jade, Color(red: 0.01, green: 0.26, blue: 0.28)], startPoint: .topLeading,
                        endPoint: .bottomTrailing))
            Image(systemName: "character.bubble.fill")
                .font(.system(size: size * 0.60, weight: .medium))
                .foregroundStyle(Color.white)
                .offset(y: size * 0.025)
        }.frame(width: size, height: size)
    }
}
struct ActionStyle: ButtonStyle {
    var filled = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .foregroundStyle(filled ? Color.white : Color.ink)
            .padding(.horizontal, 12).frame(height: 32)
            .background(filled ? Color.jade : Color.ink.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
            .opacity(configuration.isPressed ? 0.66 : 1)
    }
}

struct GlyphButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovered = false
    init(_ symbol: String, _ label: String, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .frame(width: 28, height: 28)
                .foregroundStyle(hovered ? Color.ink : .secondary)
                .background(hovered ? Color.ink.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label).onHover { hovered = $0 }
    }
}

extension View {
    func paper(_ padding: CGFloat = 14) -> some View {
        self.padding(padding).background(Color.sheet, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.rule, lineWidth: 0.7))
    }
}

private final class SelectText: NSTextView {
    var ask: (() -> Void)?
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        if ask != nil && selectedRange.length > 0 {
            let option = NSMenuItem(title: "看用法", action: #selector(explain), keyEquivalent: "")
            option.target = self
            menu.insertItem(.separator(), at: 0)
            menu.insertItem(option, at: 0)
        }
        return menu
    }
    @objc func explain() { ask?() }
}

// Keep composition in AppKit. Replacing a marked range from SwiftUI would
// prematurely commit Chinese input and schedule a request for partial text.
struct TextSurface: NSViewRepresentable {
    var text: String
    var size: CGFloat = 15
    var focus = 0
    var change: ((String, Bool) -> Void)?
    var select: ((String) -> Void)?
    var usage: ((String) -> Void)?
    var label = "英文原文"

    final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: TextSurface
        var focus = 0
        var updating = false
        init(_ owner: TextSurface) { self.owner = owner }
        func textDidChange(_ notification: Notification) {
            guard !updating, let text = notification.object as? NSTextView else { return }
            owner.change?(text.string, text.hasMarkedText())
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let text = notification.object as? NSTextView,
                !text.hasMarkedText(), text.selectedRange.length > 0
            else { return }
            owner.select?((text.string as NSString).substring(with: text.selectedRange))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = change != nil
        scroll.autohidesScrollers = true
        let view = SelectText(frame: .zero)
        view.delegate = context.coordinator
        view.drawsBackground = false
        view.isEditable = change != nil
        view.isSelectable = true
        view.isRichText = false
        view.importsGraphics = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.allowsUndo = change != nil
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = .zero
        view.setAccessibilityLabel(label)
        scroll.documentView = view
        return scroll
    }
    private var attributes: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = size * (change == nil ? 1.6 : 1.38)
        return [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let textView = view.documentView as? SelectText else { return }
        let coordinator = context.coordinator
        coordinator.owner = self
        coordinator.updating = true
        defer { coordinator.updating = false }
        if !textView.hasMarkedText() && textView.string != text {
            textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attributes))
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        textView.typingAttributes = attributes
        if let usage {
            textView.ask = { [weak textView] in
                guard let textView else { return }
                usage((textView.string as NSString).substring(with: textView.selectedRange))
            }
        }
        if focus != 0 && focus != coordinator.focus {
            coordinator.focus = focus
            DispatchQueue.main.async { [weak textView] in textView?.window?.makeFirstResponder(textView) }
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard change == nil, let width = proposal.width, width > 0 else { return nil }
        let measured = (text as NSString).boundingRect(
            with: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
        return CGSize(width: width, height: ceil(measured.height) + 3)
    }
}

struct WritingField: View {
    let placeholder: String
    let text: String
    var height: CGFloat = 86
    var focus = 0
    var selection: ((String) -> Void)?
    let change: (String, Bool) -> Void
    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder).foregroundStyle(.tertiary).font(.system(size: 15)).allowsHitTesting(false)
            }
            TextSurface(text: text, focus: focus, change: change, select: selection, label: placeholder)
        }.frame(height: height)
    }
}
