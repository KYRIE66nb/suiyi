import XCTest

@testable import RegionKit
@testable import SuiYi
@testable import Translation

final class InlineTests: XCTestCase {
    private func item(
        _ text: String, _ other: String, y: CGFloat, lines: CGFloat = 1, room: ClosedRange<CGFloat>,
        right: CGFloat = 1017, reach: CGFloat = 1017,
        marker: String = "", aside: ClosedRange<CGFloat>? = nil, bubble: ChatBlock.Bubble? = nil
    ) -> InlineItem {
        let rect = CGRect(x: 300, y: y, width: 700, height: lines * 21 - 3)
        let block = ChatBlock(
            text: text, marker: marker, content: marker.isEmpty ? 300 : 320, rect: rect,
            lines: (0..<Int(lines)).map {
                ChatLine(
                    text: "", frame: CGRect(x: 301, y: CGFloat($0) * 21 + 2, width: 690, height: 14), width: 1,
                    pixels: [0])
            },
            room: CGRect(x: 297, y: room.lowerBound, width: right - 297, height: room.upperBound - room.lowerBound),
            reach: reach, size: nil, background: 0xFFFFFF, ink: 0, aside: aside, bubble: bubble, tail: rect.maxX)
        return Segments.isChinese(text)
            ? InlineItem(block: block, chinese: text, english: other)
            : InlineItem(block: block, chinese: other, english: text)
    }

    private func flow(_ items: [InlineItem], choices: inout [String: InlineFlow.Choice]) -> InlineFlow {
        InlineFlow(items, textSize: 15, choices: &choices)
    }

    private func fontSize(_ text: InlineFlow.Text) -> CGFloat {
        (text.string.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
    }

    private let chinese = String(repeating: "已经检查了三个文件", count: 6)
    private let english = String(repeating: "I have already checked three files. ", count: 5)

    /// Every line of the original in its real size.
    private func assertOriginal(_ section: InlineFlow.Section, _ items: [InlineItem], line: UInt = #line) {
        let sizes = section.members.flatMap { items[$0].block.lines.map(\.frame.size) }
        XCTAssertEqual(section.lines.map(\.frame.size), sizes, line: line)
    }

    func testAllChineseOfAPassageIsAboveAllOfItsEnglish() throws {
        var choices: [String: InlineFlow.Choice] = [:]
        let items = [
            item("已经检查了三个文件。", "Three files are checked.", y: 100, room: 80...130),
            item("保留设置。", "Keep the settings.", y: 130, room: 119...160, marker: "•"),
            item("运行测试。", "Run the tests.", y: 160, room: 149...210, marker: "•"),
        ]
        let section = try XCTUnwrap(flow(items, choices: &choices).sections.first)
        XCTAssertEqual(section.members, [0, 1, 2])
        assertOriginal(section, items)
        XCTAssertEqual(section.texts.count, 1)
        XCTAssertTrue(section.texts[0].string.string.hasPrefix("Three files are checked."))
        XCTAssertTrue(section.texts[0].string.string.hasSuffix("Run the tests."))
        XCTAssertLessThan(try XCTUnwrap(section.lines.last).frame.maxY, section.texts[0].frame.minY)
        XCTAssertEqual(fontSize(section.texts[0]), 15 * 0.88)
    }

    func testChineseTranslationIsAboveTheEnglishOriginal() throws {
        var choices: [String: InlineFlow.Choice] = [:]
        let items = [item(english, chinese, y: 100, lines: 3, room: 78...200)]
        let section = try XCTUnwrap(flow(items, choices: &choices).sections.first)
        assertOriginal(section, items)
        XCTAssertEqual(fontSize(section.texts[0]), 15)
        XCTAssertLessThanOrEqual(section.texts[0].frame.maxY, try XCTUnwrap(section.lines.first).frame.minY)
        XCTAssertLessThanOrEqual(section.frame.maxY, 200)
    }

    func testAnOriginalWithEnoughSpaceBelowIsNotTouched() throws {
        var choices: [String: InlineFlow.Choice] = [:]
        let section = try XCTUnwrap(
            flow([item(chinese, "Three files.", y: 100, lines: 2, room: 78...180)], choices: &choices).sections.first)
        XCTAssertTrue(section.lines.isEmpty && section.covers.isEmpty)
        XCTAssertGreaterThanOrEqual(section.texts[0].frame.minY, 137)
        XCTAssertTrue(section.frame.contains(CGRect(x: 301, y: 102, width: 690, height: 35)))
    }

    func testSizeStaysOnceItWasChosenForAFinishedPassage() throws {
        var choices: [String: InlineFlow.Choice] = [:]
        let next = item("下一段文字内容", "Next.", y: 400, room: 380...430)
        let long = english + english
        func size(_ room: ClosedRange<CGFloat>, reach: CGFloat = 1017, isLast: Bool) throws -> CGFloat {
            let first = item(chinese, long, y: 100, lines: 2, room: room, reach: reach)
            return try fontSize(
                XCTUnwrap(flow(isLast ? [first] : [first, next], choices: &choices).sections.first).texts[0])
        }
        let full = 15 * 0.88
        // While a reply is still growing at the end, nothing is final.
        XCTAssertLessThan(try size(96...168, isLast: true), full)
        XCTAssertEqual(try size(60...260, isLast: true), full)
        // Later, more height, for example after scrolling, does not make the text grow again.
        let small = try size(96...168, isLast: false)
        XCTAssertLessThan(small, full)
        XCTAssertEqual(try size(60...260, isLast: false), small)
        // Something beside the text went away. The narrow space must not decide the size forever.
        XCTAssertEqual(try size(60...260, reach: 1260, isLast: false), full)
    }

    func testANarrowParagraphDoesNotNarrowItsNeighbours() {
        var choices: [String: InlineFlow.Choice] = [:]
        var items = [
            item("第一段文字内容", "First.", y: 100, room: 80...130), item("第二段文字内容", "Second.", y: 130, room: 119...160),
        ]
        XCTAssertEqual(flow(items, choices: &choices).sections.map(\.members), [[0, 1]])
        items[1] = item("第二段文字内容", "Second.", y: 130, room: 119...172, right: 700)
        XCTAssertEqual(flow(items, choices: &choices).sections.map(\.members), [[0], [1]])
    }

    func testSpaceBesideTheColumnIsUsedBeforeTheTextBecomesSmaller() throws {
        var choices: [String: InlineFlow.Choice] = [:]
        let section = try XCTUnwrap(
            flow(
                [item(chinese, String(english.prefix(140)), y: 100, lines: 2, room: 96...158, reach: 1260)],
                choices: &choices
            ).sections
                .first)
        XCTAssertEqual(fontSize(section.texts[0]), 15 * 0.88)
        XCTAssertGreaterThan(section.frame.maxX, 1017)
        XCTAssertLessThanOrEqual(section.frame.maxX, 1260)
        XCTAssertLessThanOrEqual(section.frame.maxY, 158)
    }

    func testRowsKeepTheirOriginalAndShowTheTranslationBesideIt() throws {
        var choices: [String: InlineFlow.Choice] = [:]
        let row = item("运行了两条命令", "Ran 2 commands", y: 100, room: 80...130, aside: 620...1017)
        let next = item(chinese, english, y: 140, lines: 2, room: 119...230)
        let sections = flow([row, next], choices: &choices).sections
        XCTAssertEqual(sections.map(\.members), [[0], [1]])
        XCTAssertTrue(sections[0].covers.isEmpty)
        XCTAssertEqual(sections[0].texts.map(\.string.string), ["Ran 2 commands"])
        XCTAssertEqual(sections[0].frame.minX, 620)
        XCTAssertGreaterThanOrEqual(sections[1].frame.minY, sections[0].frame.maxY)
    }

    func testALongRowGetsItsTranslationInTwoLinesAndKeepsItsOriginal() throws {
        var choices: [String: InlineFlow.Choice] = [:]
        let row = item("Stop a temporary width", chinese, y: 100, room: 90...128, aside: 620...1000)
        let section = try XCTUnwrap(flow([row], choices: &choices).sections.first)
        XCTAssertTrue(section.lines.isEmpty && section.covers.isEmpty)
        XCTAssertEqual(section.texts.map(\.string.string), [chinese])
        XCTAssertEqual(section.frame.minX, 620)
        XCTAssertLessThanOrEqual(section.frame.maxX, 1000)
    }

    func testBubbleGrowsInsteadOfShrinkingItsText() throws {
        var choices: [String: InlineFlow.Choice] = [:]
        func section(isTop: Bool) throws -> InlineFlow.Section {
            let bubble = ChatBlock.Bubble(
                rect: CGRect(x: 284, y: 88, width: 732, height: 62), start: 100, below: 34, isTop: isTop, isBottom: true
            )
            let items = [item(chinese, english + english.prefix(88), y: 100, lines: 2, room: 90...148, bubble: bubble)]
            let section = try XCTUnwrap(flow(items, choices: &choices).sections.first)
            let grown = try XCTUnwrap(section.bubble)
            assertOriginal(section, items)
            XCTAssertLessThanOrEqual(grown.maxY, 184)
            XCTAssertEqual(grown.maxX, bubble.rect.maxX)
            XCTAssertTrue(
                grown.contains(section.texts[0].frame) && section.lines.allSatisfy { grown.contains($0.frame) })
            return section
        }
        let whole = try section(isTop: true)
        XCTAssertEqual(fontSize(whole.texts[0]), 15 * 0.88)
        XCTAssertLessThan(try XCTUnwrap(whole.bubble).minX, 284)
        // Below other text in the same bubble, one part must not be wider than the rest.
        choices = [:]
        let part = try section(isTop: false)
        XCTAssertEqual(try XCTUnwrap(part.bubble).minX, 284)
        XCTAssertTrue(part.isBubbleOpen)
    }

    func testSeparatePassagesDoNotUseTheSameBlankSpace() {
        var choices: [String: InlineFlow.Choice] = [:]
        let items = [
            item(chinese, english, y: 104, lines: 2, room: 90...160),
            item(chinese + "。", english, y: 187, room: 150...232),
        ]
        let sections = flow(items, choices: &choices).sections
        XCTAssertEqual(sections.map(\.members), [[0], [1]])
        XCTAssertLessThanOrEqual(sections[0].frame.maxY, 160)
        XCTAssertGreaterThanOrEqual(sections[1].frame.minY, sections[0].frame.maxY)
        XCTAssertLessThanOrEqual(sections[1].frame.maxY, 232)
    }

    func testDenseTextIsShortenedRatherThanCoveringItsSurroundings() throws {
        var choices: [String: InlineFlow.Choice] = [:]
        let long = String(repeating: english, count: 3)
        let section = try XCTUnwrap(
            flow([item(chinese, long, y: 100, lines: 2, room: 97...150)], choices: &choices).sections.first)
        XCTAssertGreaterThanOrEqual(section.frame.minY, 97)
        XCTAssertLessThanOrEqual(section.frame.maxY, 150)
    }

    @MainActor func testScrollingAndChangesMoveOrHideASectionButNeverResizeIt() {
        let view = InlineView()
        let items = [
            item("第一段文字内容", "First.", y: 100, room: 80...130), item("第二段文字内容", "Second.", y: 130, room: 119...160),
            item("第三段文字内容", "Third.", y: 300, room: 280...330),
        ]
        view.update(InlinePage(items: items, offsets: [0, 0, 0], viewport: 48...700, textSize: 15), status: nil)
        let before = view.visibleSections().map(\.section.frame)
        XCTAssertEqual(before.count, 2)
        view.update(InlinePage(items: items, offsets: [-30, -30, -30], viewport: 48...700, textSize: 15), status: nil)
        XCTAssertEqual(view.visibleSections().map(\.section.frame), before)
        XCTAssertEqual(view.visibleSections().map(\.dy), [-30, -30])
        // One changed paragraph hides its passage. Its neighbours are not arranged again.
        view.update(InlinePage(items: items, offsets: [0, nil, 0], viewport: 48...700, textSize: 15), status: nil)
        XCTAssertEqual(view.visibleSections().map(\.section.frame), [before[1]])
    }

    func testASectionThatOnlyMovedIsNotDrawnAgain() throws {
        var choices: [String: InlineFlow.Choice] = [:]
        for style in InlineStyle.allCases {
            let first = item(
                style == .chinese ? english : chinese, style == .chinese ? chinese : english, y: 104, lines: 2,
                room: 90...200)
            let moved = InlineItem(block: first.block.moved(by: -33), chinese: first.chinese, english: first.english)
            let other = InlineItem(block: first.block, chinese: first.chinese + "。", english: first.english + "!")
            func section(_ item: InlineItem) throws -> InlineFlow.Section {
                try XCTUnwrap(
                    InlineFlow([item], textSize: 15, style: style, choices: &choices).sections.first, style.title)
            }
            let old = try section(first)
            XCTAssertEqual(try section(moved).shift(from: old, [moved], [first]), -33, style.title)
            XCTAssertEqual(old.shift(from: old, [first], [first]), 0)
            XCTAssertNil(try section(other).shift(from: old, [other], [first]), style.title)
        }
    }

    /// Draws the layers of a view as they appear on the screen, with the first row at the top.
    @MainActor private func picture(_ view: NSView) throws -> [UInt32] {
        let (width, height) = (Int(view.bounds.width), Int(view.bounds.height))
        var pixels = [UInt32](repeating: 0, count: width * height)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(
                CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            CATransaction.flush()
            try XCTUnwrap(view.layer).render(in: context)
        }
        return pixels
    }

    @MainActor func testTranslationsMoveWithTheImageOfThePage() throws {
        let overlay = InlineOverlay()
        overlay.panel.setFrame(CGRect(x: 0, y: 0, width: 760, height: 400), display: false)
        let view = overlay.view
        let page = InlinePage(
            items: [item(chinese, english, y: 100, lines: 2, room: 90...200)], offsets: [0], viewport: 48...300,
            textSize: 15)
        view.update(page, status: nil)
        let still = try picture(view)
        XCTAssertTrue(still.contains { $0 != 0 })
        func row(_ pixels: [UInt32], _ y: Int) -> ArraySlice<UInt32> { pixels[(y * 760)..<((y + 1) * 760)] }

        // Each row of the image has its own colour. It must appear at the same place in the window.
        let image = try XCTUnwrap(
            ChatLine(
                text: "", frame: CGRect(x: 0, y: 0, width: 760, height: 400), width: 760,
                pixels: (0..<400).flatMap { y in [UInt32](repeating: UInt32(y) << 8 | 0x40, count: 760) }
            ).image())
        overlay.follow(image, moved: 37)
        let moved = try picture(view)
        for y in 0..<400 {
            let first = row(moved, y).first
            XCTAssertEqual(first, (48..<300).contains(y) ? 0xFF00_0040 | UInt32(y) << 8 : 0, "\(y)")
        }
        // The translation is drawn over the image exactly as before, 37 points further down.
        var count = 0
        for y in 48..<263 {
            for (a, b) in zip(row(still, y), row(moved, y + 37)) {
                let alpha = a >> 24
                count += alpha > 0 ? 1 : 0
                let behind = UInt32(y + 37) << 8 | 0x40
                for shift in [0, 8, 16] as [UInt32] {
                    let expected = Int(a >> shift & 255) + Int((behind >> shift & 255) * (255 - alpha) / 255)
                    guard abs(expected - Int(b >> shift & 255)) > 2 else { continue }
                    return XCTFail("row \(y)")
                }
            }
        }
        XCTAssertGreaterThan(count, 500)
        overlay.release()
        view.move(by: 0)
        XCTAssertEqual(try picture(view), still)
    }

    func testALongTranslationUsesTheEmptyPageBeforeItBecomesSmaller() throws {
        let long = String(repeating: english, count: 3)
        func section(_ style: InlineStyle, spare: CGFloat?) throws -> InlineFlow.Section {
            var block = item(chinese, long, y: 100, lines: 2, room: 90...150).block
            block.spare = spare
            var choices: [String: InlineFlow.Choice] = [:]
            return try XCTUnwrap(
                InlineFlow(
                    [InlineItem(block: block, chinese: chinese, english: long)], textSize: 15, style: style,
                    choices: &choices
                ).sections.first)
        }
        XCTAssertLessThan(try fontSize(section(.both, spare: nil).texts[0]), 15 * 0.88)
        let both = try section(.both, spare: 600)
        XCTAssertEqual(fontSize(both.texts[0]), 15 * 0.88)
        XCTAssertGreaterThan(both.frame.maxY, 150)
        let whole = try section(.english, spare: 600)
        XCTAssertGreaterThan(whole.frame.maxY, 150)
        XCTAssertLessThanOrEqual(whole.frame.maxY, 600)
        XCTAssertEqual(
            whole.glyphs.last.map { CTLineGetStringRange($0.line) }.map { $0.location + $0.length }, long.utf16.count)
    }

    func testCellsAreNeverJoinedWithOtherText() {
        var items = ["第一段文字内容", "第二段文字内容", "第三段文字内容"].enumerated().map {
            item($1, "Text \($0).", y: 100 + 30 * CGFloat($0), room: (80 + 30 * CGFloat($0))...(130 + 30 * CGFloat($0)))
        }
        XCTAssertEqual(InlineFlow.groups(items, textSize: 15), [[0, 1, 2]])
        var cell = items[1].block
        cell.isCell = true
        items[1] = InlineItem(block: cell, chinese: items[1].chinese, english: items[1].english)
        for isWhole in [true, false] {
            XCTAssertTrue(InlineFlow.groups(items, textSize: 15, isWhole: isWhole).contains([1]))
        }
    }

    func testTheTranslationIsBoldUpToTheSamePlace() {
        func bold(_ end: Emphasis.End, _ text: String) -> String? {
            Emphasis.boundary(end, in: text).map { text[..<$0].trimmingCharacters(in: .whitespaces) }
        }
        XCTAssertEqual(bold(.colon, "Known issue: scrolling, for now."), "Known issue:")
        XCTAssertEqual(bold(.sentence(1), "It is 1.6% similar. The limit is 80%."), "It is 1.6% similar.")
        XCTAssertEqual(bold(.sentence(2), "不会。没有重复。其他项目没有检查。"), "不会。没有重复。")
        XCTAssertEqual(
            bold(.clause, "Only 1,000 notes of one student; not others."), "Only 1,000 notes of one student;")
        // Without the same division it stays regular rather than becoming bold as a whole.
        XCTAssertNil(bold(.sentence(1), "One single sentence."))
        XCTAssertNil(bold(.clause, "No mark at all"))
    }

    /// Measured in a client that shows ordinary Chinese text in a medium weight.
    func testABoldSentenceIsBoldToItsEnd() {
        func count(_ weights: [CGFloat]) -> Int {
            var previous: CGFloat?
            return weights.prefix { weight in
                defer { previous = weight }
                return Emphasis.continuesBold(weight, limit: 0.864, after: previous)
            }.count
        }
        XCTAssertEqual(count([0.908, 0.849, 0.727, 0.744]), 2)
        XCTAssertEqual(count([0.836, 0.871, 0.781]), 0)
        XCTAssertEqual(count([0.9, 0.65]), 1)
    }

    // MARK: One language

    private func whole(_ items: [InlineItem], _ style: InlineStyle = .english) -> InlineFlow {
        var choices: [String: InlineFlow.Choice] = [:]
        return InlineFlow(items, textSize: 15, style: style, choices: &choices)
    }

    private func fonts(_ section: InlineFlow.Section) -> [NSFont] {
        section.glyphs.compactMap { glyphs in
            let run = (CTLineGetGlyphRuns(glyphs.line) as? [CTRun])?.first
            return run.flatMap { (CTRunGetAttributes($0) as NSDictionary)[kCTFontAttributeName] as? NSFont }
        }
    }

    func testEachStyleTranslatesOnlyTheOtherLanguage() {
        XCTAssertEqual([true, false].map(InlineStyle.both.translates), [true, true])
        XCTAssertEqual([true, false].map(InlineStyle.chinese.translates), [false, true])
        XCTAssertEqual([true, false].map(InlineStyle.english.translates), [true, false])
    }

    func testAReplacedParagraphKeepsItsPlaceAndSize() throws {
        let items = [
            item("第一段文字内容", "First.", y: 100, room: 80...130), item("第二段文字内容", "Second.", y: 130, room: 119...160),
            item("第三段文字内容", "Third.", y: 160, room: 149...210, marker: "•"),
        ]
        let section = try XCTUnwrap(whole(items).sections.first)
        XCTAssertEqual(section.members, [0, 1, 2])
        XCTAssertTrue(section.texts.isEmpty)
        XCTAssertEqual(section.glyphs.map(\.origin.y), [section.glyphs[0].origin.y].flatMap { [$0, $0 + 30, $0 + 60] })
        XCTAssertEqual(fonts(section).map(\.pointSize), [15, 15, 15])
        // The text of a list item starts after its bullet.
        XCTAssertEqual(section.glyphs[2].origin.x - section.glyphs[0].origin.x, 19, accuracy: 1)
        for item in items { XCTAssertTrue(section.covers.contains { $0.contains(item.block.rect) }) }
    }

    func testALongerParagraphOnlyMovesTheNextOnesAsFarAsNeeded() throws {
        let items = [
            item(chinese, english, y: 100, lines: 1, room: 80...130),
            item("第二段文字内容", "Second.", y: 130, room: 119...160),
            item("第三段文字内容", "Third.", y: 220, room: 160...260),
        ]
        let sections = whole(items).sections
        let glyphs = sections.flatMap(\.glyphs)
        XCTAssertGreaterThan(glyphs.count, items.count)
        for (above, below) in zip(glyphs, glyphs.dropFirst()) {
            XCTAssertGreaterThanOrEqual(below.origin.y - above.origin.y, 15)
        }
        let alone = try XCTUnwrap(whole([items[2]]).sections.first).glyphs[0].origin
        XCTAssertEqual(try XCTUnwrap(glyphs.last).origin, alone)
    }

    func testParagraphsStayFurtherApartThanTheirLines() throws {
        let items = [
            item(chinese, english, y: 100, room: 80...130), item(chinese, english, y: 136, room: 119...166),
            item("第一项内容", "First.", y: 172, room: 155...188, marker: "1."),
            item("第二项内容", "Second.", y: 194, room: 187...212, marker: "2."),
            item("最后一段文字", "Last.", y: 230, room: 213...400),
        ]
        let section = try XCTUnwrap(whole(items).sections.first)
        XCTAssertEqual(section.members, Array(items.indices))
        let lines = (section.glyphs.count - 3) / 2
        XCTAssertGreaterThan(lines, 1)
        let gaps = zip(section.glyphs, section.glyphs.dropFirst()).map { $1.origin.y - $0.origin.y }
        for (i, gap) in gaps.enumerated() where i != 2 * lines {
            // Lines keep their usual distance, and each paragraph is clearly further away.
            if (i + 1) % lines == 0 || i > 2 * lines {
                XCTAssertGreaterThan(gap, gaps[0] + 3)
            } else {
                XCTAssertEqual(gap, gaps[0], accuracy: 1)
            }
        }
        // List items stay as close as they are.
        XCTAssertEqual(gaps[2 * lines], 22, accuracy: 1)
    }

    func testATranslationThatDoesNotFitLeavesTheOriginal() {
        let long = String(repeating: english, count: 4)
        XCTAssertTrue(whole([item(chinese, long, y: 100, lines: 2, room: 97...143)]).sections.isEmpty)
        XCTAssertTrue(whole([item("运行了两条命令", long, y: 100, room: 90...128, aside: 1012...1017)]).sections.isEmpty)
    }

    func testABubbleBecomesWiderBeforeItsTextBecomesSmaller() throws {
        let bubble = ChatBlock.Bubble(
            rect: CGRect(x: 284, y: 88, width: 732, height: 41), start: 100, below: 17, isTop: true, isBottom: true)
        let text = String(english.prefix(120))
        let section = try XCTUnwrap(
            whole([item(String(chinese.prefix(46)), text, y: 100, room: 90...128, bubble: bubble)]).sections.first)
        let grown = try XCTUnwrap(section.bubble)
        XCTAssertEqual(grown.maxX, bubble.rect.maxX)
        XCTAssertTrue(grown.minX < 284 || grown.maxY > bubble.rect.maxY)
        XCTAssertLessThanOrEqual(grown.maxY, bubble.rect.maxY + 17)
        XCTAssertEqual(Set(fonts(section).map(\.pointSize)), [15])
        for glyphs in section.glyphs { XCTAssertTrue(grown.contains(glyphs.origin)) }
    }

    func testTheArrowOfARowFollowsItsText() throws {
        var row = item("Ran 2 commands in the project folder", "运行了命令", y: 100, room: 80...130, aside: 1025...1300)
            .block
        row.arrow = ChatLine(
            text: "", frame: CGRect(x: 1008, y: 4, width: 5, height: 9), width: 5,
            pixels: .init(repeating: 0, count: 45))
        for text in ["运行了命令", String(chinese.prefix(20))] {
            let section = try XCTUnwrap(
                whole([InlineItem(block: row, chinese: text, english: row.text)], .chinese).sections.first)
            let line = try XCTUnwrap(section.glyphs.first)
            let end = line.origin.x + CGFloat(CTLineGetTypographicBounds(line.line, nil, nil, nil))
            let arrow = try XCTUnwrap(section.lines.first).frame
            XCTAssertEqual(arrow.minX - end, 1008 - row.rect.maxX, accuracy: 1)
            XCTAssertEqual(arrow.minY, 104)
            // The old arrow is painted over.
            XCTAssertGreaterThan(try XCTUnwrap(section.covers.first).maxX, 1013)
        }
    }

    @MainActor func testChangingTheStyleArrangesThePageAgain() {
        let view = InlineView()
        let items = [item("第一段文字内容", "First.", y: 100, room: 80...160)]
        func show(_ style: InlineStyle) -> InlineFlow.Section? {
            view.update(
                InlinePage(items: items, offsets: [0], viewport: 48...700, textSize: 15, style: style), status: nil)
            return view.visibleSections().first?.section
        }
        XCTAssertEqual(show(.both)?.texts.count, 1)
        XCTAssertEqual(show(.english)?.glyphs.count, 1)
        XCTAssertEqual(show(.both)?.glyphs.count, 0)
    }

    @MainActor func testTheSwitchReportsAChoiceAndNeverTakesTheKeyboard() throws {
        let switcher = InlineSwitch()
        XCTAssertFalse(switcher.panel.canBecomeKey)
        XCTAssertFalse(switcher.panel.canBecomeMain)
        XCTAssertTrue(switcher.panel.styleMask.contains(.nonactivatingPanel))
        var chosen: [InlineStyle] = []
        switcher.choose = { chosen.append($0) }
        let buttons = try XCTUnwrap(switcher.panel.contentView).subviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.map(\.title), ["双语", "中文", "英文"])
        XCTAssertTrue(buttons.allSatisfy { $0.acceptsFirstMouse(for: nil) })
        for button in buttons { button.performClick(nil) }
        XCTAssertEqual(chosen, [.both, .chinese, .english])
        switcher.style = .chinese
        XCTAssertEqual(buttons.map(\.state), [.off, .on, .off])
    }

    @MainActor func testBatchesRespectLimitsAndIsolateUnmatchedParagraphs() {
        let texts = (0..<10).map { "paragraph \($0)" }
        XCTAssertEqual(InlineMode.batches(texts, alone: []).map(\.count), [8, 2])
        XCTAssertEqual(InlineMode.batches(texts, alone: [texts[1]]).map(\.count), [1, 1, 8])
        let long = [String(repeating: "a", count: 900), String(repeating: "b", count: 900)]
        XCTAssertEqual(InlineMode.batches(long, alone: []).count, 2)
    }

    @MainActor func testAnswersInTheSourceLanguageOrWithoutNamesAreNotUsed() {
        let texts = ["Ran a command, used menu bar", "Open AppModel.swift now", "先不要改代码", "重启随译"]
        let parts = ["Ran a command, used the menu bar", "现在打开它", "Do not change the code yet", "Restart 随译"]
        XCTAssertEqual(
            InlineMode.usable(parts, for: texts), [texts[2]: parts[2], texts[3]: parts[3]])
        XCTAssertTrue(InlineMode.usable([], for: texts).isEmpty)
    }

    @MainActor func testOlderPreferencesLoadAndInlineIsOffUntilChosen() throws {
        let suite = "SuiYiTests.inline." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = Preferences(profiles: [.codingPlan], clients: [.codex, .claude])
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        json.removeValue(forKey: "inline")
        json.removeValue(forKey: "inlineStyle")
        defaults.set(try JSONSerialization.data(withJSONObject: json), forKey: "preferences.v1")

        let model = AppModel(defaults: defaults)
        XCTAssertEqual(model.prefs.profiles.count, 1)
        XCTAssertTrue(model.inlineClients.isEmpty)
        model.setInline(.claude, true)
        XCTAssertEqual(AppModel(defaults: defaults).inlineClients, [.claude])
        XCTAssertEqual(AppModel(defaults: defaults).prefs.clients, [.codex, .claude])
        XCTAssertEqual(model.inlineStyle, .both)
        let mode = InlineMode(model: model)
        mode.choose(.english)
        XCTAssertEqual(AppModel(defaults: defaults).inlineStyle, .english)
        XCTAssertEqual(AppModel(defaults: defaults).inlineClients, [.claude])
    }
}
