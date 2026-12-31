import AppKit
import XCTest

@testable import RegionKit
@testable import SuiYi

/// Draws a synthetic chat, then runs real recognition, paragraph detection and layout on its pixels.
final class InlinePageTests: XCTestCase {
    private static let card = CGRect(x: 300, y: 420, width: 720, height: 84)
    private static let composer = CGRect(x: 280, y: 760, width: 760, height: 60)
    private static let pairs = [
        ("先不要改代码。请你解释一下为什么会出现重复请求。", "Do not change the code yet. Please explain why the duplicate requests happen."),
        (
            "The build finished successfully, but two tests are still failing on macOS 14. I traced both of them to the same root cause in the retry logic.",
            "构建已成功完成，但在 macOS 14 上仍有两项测试失败。我查到两者的根本原因相同，都在重试逻辑里。"
        ),
        (
            "已经检查了三个文件，没有发现其他调用方。下一步是补充测试，然后运行一次完整的检查，确认没有其他问题以后再提交。",
            "I have checked three files and found no other callers. The next step is to add tests, then run a full check, and commit only after confirming there are no other problems."
        ),
        ("Run the full test suite before you commit.", "提交前请运行完整的测试。"),
        ("保留当前的模型和用户设置。", "Keep the current model and the user settings."),
        ("Do you want me to fix it now, or wait until the review is done?", "要我现在修复，还是等评审完成后再改？"),
    ]

    private func page(dark: Bool, scale: CGFloat) throws -> CGContext {
        let size = CGSize(width: 1100, height: 860)
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.translateBy(x: 0, y: size.height * scale)
        context.scaleBy(x: scale, y: -scale)
        let ink = dark ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.12, alpha: 1)
        let line = dark ? NSColor(white: 0.32, alpha: 1) : NSColor(white: 0.85, alpha: 1)
        func write(_ text: String, _ rect: CGRect, font: NSFont = .systemFont(ofSize: 16)) {
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = 26
            style.maximumLineHeight = 26
            NSAttributedString(
                string: text, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style]
            ).draw(with: rect, options: .usesLineFragmentOrigin)
        }
        draw(in: context) {
            (dark ? NSColor(white: 0.13, alpha: 1) : .white).setFill()
            CGRect(origin: .zero, size: size).fill()
            write("Private chat title", CGRect(x: 300, y: 10, width: 300, height: 26))
            write("Fix the login problem", CGRect(x: 16, y: 90, width: 220, height: 26))
            write("Weekly report for the team", CGRect(x: 16, y: 122, width: 230, height: 26))
            (dark ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.95, alpha: 1)).setFill()
            NSBezierPath(roundedRect: CGRect(x: 560, y: 66, width: 460, height: 50), xRadius: 12, yRadius: 12).fill()
            write(Self.pairs[0].0, CGRect(x: 576, y: 78, width: 430, height: 26))
            write(Self.pairs[1].0, CGRect(x: 300, y: 140, width: 720, height: 80))
            write(Self.pairs[2].0, CGRect(x: 300, y: 208, width: 720, height: 80))
            write("• " + Self.pairs[3].0, CGRect(x: 312, y: 276, width: 700, height: 26))
            write("• " + Self.pairs[4].0, CGRect(x: 312, y: 306, width: 700, height: 26))
            line.setStroke()
            NSBezierPath(rect: Self.card.insetBy(dx: 0.5, dy: 0.5)).stroke()
            let mono = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            write("let total = items.reduce(0, +)", CGRect(x: 316, y: 430, width: 600, height: 26), font: mono)
            write("git push --force origin main", CGRect(x: 316, y: 460, width: 600, height: 26), font: mono)
            write(Self.pairs[5].0, CGRect(x: 300, y: 524, width: 720, height: 26))
            NSBezierPath(rect: Self.composer.insetBy(dx: 0.5, dy: 0.5)).stroke()
            write("My unsent draft must stay on this Mac", CGRect(x: 300, y: 776, width: 600, height: 26))
        }
        return context
    }

    private func draw(in context: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func read(_ context: CGContext, scale: CGFloat) throws -> (page: ChatPage, bitmap: Bitmap) {
        let image = try XCTUnwrap(context.makeImage())
        let frame = PageFrame(image: image, bitmap: try Bitmap(image, scale: scale))
        let lines = try PageReader.recognize(frame, columns: 0...1100)
        return (try XCTUnwrap(ChatPage(lines, bitmap: frame.bitmap)), frame.bitmap)
    }

    private func plain(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber } }

    private func items(_ blocks: [ChatBlock], _ pairs: [(String, String)]) -> [InlineItem] {
        zip(blocks, pairs).map { block, pair in
            block.text.contains(where: Prose.isHan)
                ? InlineItem(block: block, chinese: block.text, english: pair.1)
                : InlineItem(block: block, chinese: pair.1, english: block.text)
        }
    }

    private func save(_ context: CGContext, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["SUIYI_RENDER"] else { return }
        let output = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        try output.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    private func check(dark: Bool, scale: CGFloat, name: String) throws {
        let context = try page(dark: dark, scale: scale)
        let page = try read(context, scale: scale).page
        XCTAssertEqual(page.blocks.map { plain($0.text) }, Self.pairs.map { plain($0.0) }, name)
        XCTAssertEqual(page.textSize, 16, accuracy: 1, name)

        var choices: [String: InlineFlow.Choice] = [:]
        let flow = InlineFlow(items(page.blocks, Self.pairs), textSize: page.textSize, choices: &choices)
        XCTAssertEqual(flow.sections.flatMap(\.members), Array(Self.pairs.indices), name)
        for (above, below) in zip(flow.sections, flow.sections.dropFirst()) {
            XCTAssertLessThanOrEqual(above.frame.maxY, below.frame.minY + 0.5, name)
        }
        for section in flow.sections {
            XCTAssertFalse(section.frame.intersects(Self.card), name)
            XCTAssertFalse(section.frame.intersects(Self.composer), name)
        }
        draw(in: context) { flow.draw(flow.sections.map { ($0, 0) }) }
        try save(context, name)
    }

    func testLightPageAtStandardResolution() throws { try check(dark: false, scale: 1, name: "light-1x") }
    func testDarkPageAtRetinaResolution() throws { try check(dark: true, scale: 2, name: "dark-2x") }

    func testAStartPageWithADraftInTheMiddleIsNotRead() throws {
        for scale in [1, 2] as [CGFloat] {
            let context = try page(dark: false, scale: scale)
            draw(in: context) {
                NSColor.white.setFill()
                CGRect(x: 290, y: 50, width: 810, height: 810).fill()
                CGRect(x: 270, y: 700, width: 830, height: 160).fill()
                NSColor(white: 0.85, alpha: 1).setStroke()
                NSBezierPath(roundedRect: CGRect(x: 320.5, y: 340.5, width: 640, height: 240), xRadius: 16, yRadius: 16)
                    .stroke()
                let font = [NSAttributedString.Key.font: NSFont.systemFont(ofSize: 16)]
                for (i, pair) in Self.pairs.enumerated() where i != 1 {
                    (String(pair.0.prefix(38)) as NSString).draw(
                        at: CGPoint(x: 340, y: 356 + 30 * CGFloat(i)), withAttributes: font)
                }
            }
            let image = try XCTUnwrap(context.makeImage())
            let frame = PageFrame(image: image, bitmap: try Bitmap(image, scale: scale))
            let lines = try PageReader.recognize(frame, columns: 0...1100)
            XCTAssertGreaterThan(lines.filter { $0.box.minX > 330 }.count, 4)
            XCTAssertNil(ChatPage(lines, bitmap: frame.bitmap))
        }
    }

    // MARK: One language

    /// Draws the translations, then reads the result like another chat.
    private func checkWhole(_ style: InlineStyle, dark: Bool, scale: CGFloat) throws {
        let context = try page(dark: dark, scale: scale)
        let (before, bitmap) = try read(context, scale: scale)
        let shown = items(before.blocks, Self.pairs)
        let needed = shown.filter { style.translates(isChinese: $0.isChinese) }
        XCTAssertEqual(needed.count, 3)
        var choices: [String: InlineFlow.Choice] = [:]
        let flow = InlineFlow(needed, textSize: before.textSize, style: style, choices: &choices)
        XCTAssertEqual(flow.sections.flatMap(\.members).sorted(), Array(needed.indices))
        draw(in: context) { flow.draw(flow.sections.map { ($0, 0) }) }
        try save(context, "\(style)-\(dark ? "dark" : "light")")

        let (after, result) = try read(context, scale: scale)
        XCTAssertEqual(after.blocks.count, before.blocks.count)
        for (old, new) in zip(shown, after.blocks) {
            let expected = style == .chinese ? old.chinese : old.english
            XCTAssertTrue(Prose.isSame(plain(new.text), plain(expected)), new.text)
            XCTAssertEqual(new.rect.minY, old.block.rect.minY, accuracy: 7, new.text)
            XCTAssertEqual(new.marker, old.block.marker, new.text)
            XCTAssertTrue(Bitmap.isSimilar(new.ink, old.block.ink) && new.background == old.block.background)
            if old.block.bubble == nil {
                XCTAssertEqual(new.lines[0].frame.minX, old.block.lines[0].frame.minX, accuracy: 2, new.text)
            }
        }
        XCTAssertEqual(after.textSize, before.textSize, accuracy: 0.5)
        // Code, side bar and draft did not change.
        for area in [Self.card, Self.composer, CGRect(x: 0, y: 0, width: 280, height: 860)] {
            let (columns, rows) = (bitmap.columns(area.minX...area.maxX), bitmap.rows(area.minY...area.maxY))
            XCTAssertEqual(bitmap.hash(columns: columns, rows: rows), result.hash(columns: columns, rows: rows))
        }
    }

    func testAllChineseReplacesOnlyEnglish() throws {
        try checkWhole(.chinese, dark: false, scale: 1)
        try checkWhole(.chinese, dark: true, scale: 2)
    }

    func testAllEnglishReplacesOnlyChinese() throws {
        try checkWhole(.english, dark: false, scale: 1)
        try checkWhole(.english, dark: true, scale: 2)
    }

    func testASymbolLeftOutByRecognitionDoesNotMakeTextLarger() throws {
        let texts: [(text: String, size: CGFloat)] = [
            ("已经检查了三个文件，没有发现其他调用方，下一步是补充测试。", 16), ("打开「设置 → 跟随应用」。", 16),
            ("接下来要做的几件事情", 19),
        ]
        for scale in [1, 2] as [CGFloat] {
            let context = try page(dark: false, scale: scale)
            draw(in: context) {
                NSColor.white.setFill()
                CGRect(x: 290, y: 50, width: 800, height: 700).fill()
                for (i, text) in texts.enumerated() {
                    (text.text as NSString).draw(
                        at: CGPoint(x: 300, y: 80 + 50 * CGFloat(i)),
                        withAttributes: [.font: NSFont.systemFont(ofSize: text.size)])
                }
            }
            let page = try read(context, scale: scale).page
            XCTAssertEqual(page.blocks.count, texts.count)
            for (var block, text) in zip(page.blocks, texts) {
                block.text = text.text.replacingOccurrences(of: "→ ", with: "")
                XCTAssertEqual(InlineFlow.size(of: block, textSize: 16), text.size, accuracy: 0.5, text.text)
            }
        }
    }

    func testBoldTextIsRecognised() throws {
        let texts: [(lead: String, rest: String, emphasis: Emphasis)] = [
            ("", "先检查三个文件，再运行完整的测试。", .none), ("", "接下来要做的几件事情", .all),
            ("已知问题：", "滚动时会先显示原文，停下后恢复。", .lead(.colon)),
            ("不会，这两篇文章没有重复。", "我用线上的代码检查了一遍。", .lead(.sentence(1))),
            ("只比较同一个人的文章，", "不同的人之间不会比较。", .lead(.clause)), ("", "The build finished without any errors.", .none),
            ("", "What is still left to do", .all),
            ("Known issue:", " the original appears while scrolling.", .lead(.colon)),
        ]
        for scale in [1, 2] as [CGFloat] {
            let context = try page(dark: false, scale: scale)
            draw(in: context) {
                NSColor.white.setFill()
                CGRect(x: 290, y: 50, width: 800, height: 700).fill()
                for (i, text) in texts.enumerated() {
                    func part(_ value: String, isBold: Bool) -> NSAttributedString {
                        NSAttributedString(
                            string: value,
                            attributes: [
                                .font: NSFont.systemFont(ofSize: 16, weight: isBold ? .semibold : .regular),
                                .foregroundColor: NSColor(white: 0.12, alpha: 1),
                            ])
                    }
                    let line = NSMutableAttributedString(attributedString: part(text.lead, isBold: true))
                    line.append(part(text.rest, isBold: text.emphasis == .all))
                    line.draw(at: CGPoint(x: 300, y: 80 + 50 * CGFloat(i)))
                }
            }
            let page = try read(context, scale: scale).page
            let items = page.blocks.map { InlineItem(block: $0, chinese: $0.text, english: "") }
            let base = Emphasis.base(items, textSize: page.textSize)
            XCTAssertEqual(
                items.map { Emphasis.of($0, size: page.textSize, base: base) }, texts.map(\.emphasis), "\(scale)")
        }
    }

    // MARK: A long answer with the spacing of a real chat

    private static let answer = [
        ("Ran 2 commands in the project", "在项目里运行了两条命令"),
        (
            "Claude 聊天窗口里现在直接显示双语，中文在上、英文在下。原文是中文就补英文，是英文就补中文，不用另开面板。",
            "The Claude chat window now shows both languages directly, with Chinese above and English below. Chinese gets an English version and English gets a Chinese one, without another panel."
        ),
        ("看真实译文时发现的问题都已修好：", "The problems found with real translations are fixed:"),
        ("中文和英文都调大，同一画面里的正文基本一致。", "Both languages are larger, and body text on the same screen looks the same."),
        (
            "带文件路径的句子现在会翻译，没翻好的段落会单独重试一次。",
            "Sentences with file paths are translated now, and a failed paragraph is retried once by itself."
        ),
        (
            "清单图标保留在原位，行尾的折叠箭头不再混进文字。",
            "List icons stay in place, and the arrow at the end of a row is no longer part of the text."
        ),
        ("接下来请你在聊天里上下滚动，再告诉我哪里不对。", "Next, please scroll up and down in the chat and tell me what is wrong."),
    ]

    private func longAnswer(isHovered: Bool = false, scrolled: CGFloat = 0) throws -> CGContext {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 1100, height: 700, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.translateBy(x: 0, y: 700)
        context.scaleBy(x: 1, y: -1)
        func write(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, white: CGFloat = 0.1) {
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = 21
            style.maximumLineHeight = 21
            NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor(white: white, alpha: 1),
                    .paragraphStyle: style,
                ]
            ).draw(with: CGRect(x: x, y: y - scrolled, width: width, height: 100), options: .usesLineFragmentOrigin)
        }
        draw(in: context) {
            NSColor.white.setFill()
            CGRect(x: 0, y: 0, width: 1100, height: 700).fill()
            write(Self.answer[0].0, x: 300, y: 80, width: 700, white: isHovered ? 0.1 : 0.45)
            if isHovered { write("›", x: 520, y: 80, width: 20) }
            write(Self.answer[1].0, x: 300, y: 119, width: 720)
            write(Self.answer[2].0, x: 300, y: 177, width: 720)
            for i in 3...5 {
                write("•", x: 308, y: CGFloat(i) * 27 + 129, width: 20)
                write(Self.answer[i].0, x: 334, y: CGFloat(i) * 27 + 129, width: 686)
            }
            write(Self.answer[6].0, x: 300, y: 308, width: 720)
            // Covers what scrolled under the header.
            NSColor.white.setFill()
            CGRect(x: 0, y: 0, width: 1100, height: 48).fill()
            NSColor(white: 0.85, alpha: 1).setStroke()
            NSBezierPath(rect: CGRect(x: 280.5, y: 600.5, width: 760, height: 60)).stroke()
        }
        return context
    }

    func testLongAnswerKeepsTheSizeOfTheOriginal() throws {
        let context = try longAnswer()
        let page = try read(context, scale: 1).page
        XCTAssertEqual(page.blocks.map { plain($0.text) }, Self.answer.map { plain($0.0) })
        XCTAssertEqual(page.textSize, 15, accuracy: 0.5)
        XCTAssertFalse(page.blocks.contains { $0.text.hasPrefix(".") })
        XCTAssertEqual(page.blocks.map(\.marker), ["", "", "", "•", "•", "•", ""])
        func flow(isLast: Bool) -> InlineFlow {
            var blocks = page.blocks
            if !isLast { blocks[blocks.count - 1].spare = nil }
            var choices: [String: InlineFlow.Choice] = [:]
            return InlineFlow(items(blocks, Self.answer), textSize: page.textSize, choices: &choices)
        }
        // While nothing follows, the translation is on the empty page below and the original stays.
        let free = try XCTUnwrap(flow(isLast: true).sections.last)
        XCTAssertTrue(free.lines.isEmpty && free.covers.isEmpty)
        let flow = flow(isLast: false)
        // The grey tool row is not mixed with the message.
        XCTAssertEqual(flow.sections.map(\.members), [[0], [1, 2, 3, 4, 5, 6]])
        for section in flow.sections {
            let font = try XCTUnwrap(section.texts[0].string.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            let size = (section.members == [0] ? 1 : 0.88) * page.textSize
            XCTAssertTrue(InlineFlow.scales.contains { abs($0 * size - font.pointSize) < 0.01 })
            XCTAssertLessThanOrEqual(section.frame.maxX, 1100)
            // The original is moved, not resized.
            let original = section.members.flatMap { page.blocks[$0].lines.map(\.frame.size) }
            XCTAssertEqual(section.lines.map(\.frame.size), original)
        }
        draw(in: context) { flow.draw(flow.sections.map { ($0, 0) }) }
        try save(context, "answer")
    }

    @MainActor func testHoveringAndScrollingChangeNeitherSizeNorArrangement() throws {
        let first = try read(longAnswer(), scale: 1).page
        let view = InlineView()
        func show(_ page: ChatPage, _ offsets: [CGFloat?]) {
            view.update(
                InlinePage(
                    items: items(page.blocks, Self.answer), offsets: offsets, viewport: page.viewport,
                    textSize: page.textSize), status: nil)
        }
        func frames() -> [[CGRect]] {
            view.visibleSections().map { section, dy in section.texts.map { $0.frame.offsetBy(dx: 0, dy: dy) } }
        }
        show(first, first.blocks.map { _ in 0 })
        let original = frames()
        XCTAssertFalse(original.isEmpty)

        // The pointer is over the first row. Its text becomes darker and an arrow appears.
        let hover = try read(longAnswer(isHovered: true), scale: 1)
        let match = first.match(hover.bitmap)
        XCTAssertFalse(match.isUnchanged)
        show(first, match.offsets)
        XCTAssertEqual(frames(), original)
        let hovered = hover.page.continuing(first, match)
        show(hovered, hovered.match(hover.bitmap).offsets)
        XCTAssertEqual(frames(), original)

        // Scrolled by 60 points, the first row is out of sight.
        let scroll = try read(longAnswer(scrolled: 60), scale: 1)
        let moved = hovered.match(scroll.bitmap)
        show(hovered, moved.offsets)
        XCTAssertEqual(frames(), original.map { $0.map { $0.offsetBy(dx: 0, dy: -60) } })
        let scrolled = scroll.page.continuing(hovered, moved)
        show(scrolled, scrolled.match(scroll.bitmap).offsets)
        XCTAssertEqual(frames(), original.map { $0.map { $0.offsetBy(dx: 0, dy: -60) } })
    }
}
