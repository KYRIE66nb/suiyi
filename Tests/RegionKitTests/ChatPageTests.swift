import CoreText
import XCTest

@testable import RegionKit

final class ChatPageTests: XCTestCase {
    private let width = 1000
    private let height = 800

    /// White page with a composer box and one dark bar per recognised line.
    private func bitmap(
        _ lines: [OCRLine], shift: Int = 0, composer: Bool = true, icon: CGRect = .zero, bubble: CGRect = .zero
    )
        -> Bitmap
    {
        Bitmap(width: width, height: height, scale: 1) { pixels in
            pixels.update(repeating: 0xFFFFFF)
            for y in Int(bubble.minY)..<Int(bubble.maxY) {
                for x in Int(bubble.minX)..<Int(bubble.maxX) { pixels[y * width + x] = 0xF0F0F0 }
            }
            for (index, line) in lines.enumerated() {
                for y in Int(line.box.minY)..<Int(line.box.maxY) where (0..<height).contains(y + shift) {
                    for x in Int(line.box.minX)..<Int(line.box.maxX) where noise(x, y, index) {
                        pixels[(y + shift) * width + x] = 0x202020
                    }
                }
            }
            for y in Int(icon.minY)..<Int(icon.maxY) {
                for x in Int(icon.minX)..<Int(icon.maxX) { pixels[y * width + x] = 0x808080 }
            }
            if composer {
                for x in 290..<910 { for y in [700, 760] { pixels[y * width + x] = 0xDDDDDD } }
            }
        }
    }

    /// Unlike a periodic pattern, no two rows look the same, as in rendered text.
    private func noise(_ x: Int, _ y: Int, _ seed: Int) -> Bool { (x * x + y * y * 31 + x * y * 7 + seed) % 11 < 3 }

    private func line(_ text: String, x: CGFloat = 300, y: CGFloat, width: CGFloat = 590) -> OCRLine {
        OCRLine(text: text, confidence: 0.5, box: CGRect(x: x, y: y, width: width, height: 18))
    }

    func testWrappedLinesJoinAndShortRowsEndParagraphs() throws {
        let lines = [
            line("The build finished successfully, but two tests are still", y: 100),
            line("failing on macOS.", y: 126, width: 150),
            line("Do you want me to fix it now?", y: 152, width: 240),
            line("已经检查了三个文件，没有发现其他调用方，下一步是补充测试", y: 200),
            line("再运行完整的检查。", y: 226, width: 160),
        ]
        let page = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines)))
        XCTAssertEqual(
            page.blocks.map(\.text),
            [
                "The build finished successfully, but two tests are still failing on macOS.",
                "Do you want me to fix it now?", "已经检查了三个文件，没有发现其他调用方，下一步是补充测试再运行完整的检查。",
            ])
        XCTAssertEqual(page.blocks[0].background, 0xFFFFFF)
        XCTAssertEqual(page.blocks[0].ink, 0x202020)
        for (above, below) in zip(page.blocks, page.blocks.dropFirst()) {
            XCTAssertLessThanOrEqual(above.room.maxY, below.rect.minY)
        }
    }

    func testListMarkersStartParagraphsAndStayOutOfTheText() throws {
        let lines = [
            line("Please check these before you commit the change to the main", y: 100),
            line("• Run the full test suite", y: 126, width: 220), line("．保留当前的模型和用户设置", y: 152, width: 220),
            line("2. Keep the user settings", y: 178, width: 220),
        ]
        let page = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines)))
        XCTAssertEqual(page.blocks.map(\.marker), ["", "•", "•", "2."])
        XCTAssertEqual(page.blocks[2].text, "保留当前的模型和用户设置")
    }

    func testTableCellsStayApartAndShortOnesAreRead() throws {
        let lines = [
            line("The two posts were compared with each other:", y: 100, width: 400),
            line("第一篇", x: 440, y: 140, width: 48), line("第二篇", x: 660, y: 140, width: 48),
            line("作者", y: 180, width: 32), line("账号已经登记，还没有", x: 440, y: 180, width: 160),
            line("Not yet", x: 660, y: 180, width: 60), line("投稿", x: 440, y: 201, width: 32),
            line("Title", y: 240, width: 40), line("AppModel.swift", x: 440, y: 240, width: 120),
            line("26%", x: 660, y: 240, width: 40),
        ]
        let blocks = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines))).blocks
        XCTAssertEqual(
            Set(blocks.map(\.text)), [lines[0].text, "第一篇", "第二篇", "作者", "账号已经登记，还没有投稿", "Not yet", "Title"])
        XCTAssertEqual(blocks.filter { !$0.isCell }.map(\.text), [lines[0].text])
        for block in blocks where block.isCell {
            for other in blocks where other != block { XCTAssertFalse(block.room.intersects(other.rect), block.text) }
        }
        // Outside a table, such short texts are buttons or names.
        let alone = [lines[0], line("作者", y: 180, width: 32), line("Title", y: 240, width: 40)]
        XCTAssertEqual(try XCTUnwrap(ChatPage(alone, bitmap: bitmap(alone))).blocks.count, 1)
    }

    func testTheEmptyPageBelowIsUsedOnlyWhileItIsEmpty() throws {
        let lines = [
            line("Another paragraph above the last one", y: 100, width: 300),
            line("The last paragraph so far", y: 200, width: 240),
        ]
        let page = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines)))
        XCTAssertEqual(try XCTUnwrap(page.blocks[1].spare), 686, accuracy: 2)
        XCTAssertLessThan(page.blocks[1].room.maxY, 240)
        // A row of small buttons appears on hovering.
        let buttons = CGRect(x: 300, y: 250, width: 120, height: 16)
        XCTAssertEqual(page.match(bitmap(lines, icon: buttons)).offsets, [0, 0])
        // The next message arrives.
        let more =
            lines + [line("And one more message", y: 300, width: 200), line("with two paragraphs", y: 340, width: 200)]
        let next = bitmap(more + [line("in all of it", y: 380, width: 200)])
        let match = page.match(next)
        XCTAssertEqual(match.offsets, [0, nil])
        let after = try XCTUnwrap(ChatPage(more, bitmap: next)).continuing(page, match)
        XCTAssertLessThan(try XCTUnwrap(after.blocks[1].spare), 300)
    }

    func testStatusIconsStayVisibleBesideTheirText() throws {
        let lines = [
            line("I will check these steps before the release of the app", y: 100),
            line("◎ 确定窗口内双语的方案", y: 140, width: 200),
        ]
        let page = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines)))
        XCTAssertEqual(page.blocks[1].text, "确定窗口内双语的方案")
        XCTAssertEqual(page.blocks[1].marker, "")
        XCTAssertGreaterThan(page.blocks[1].room.minX, 312)
        // A dashed circle may be read as several symbols.
        let dashed = [lines[0], line("^冫清理临时文件", y: 140, width: 130)]
        XCTAssertEqual(try XCTUnwrap(ChatPage(dashed, bitmap: bitmap(dashed))).blocks.last?.text, "清理临时文件")
    }

    func testIconsReadAsLettersOrMissedAreStillIcons() throws {
        let intro = line("I will check these steps before the release of the app", y: 100)
        let icon = CGRect(x: 300, y: 142, width: 14, height: 14)
        let image = bitmap([intro, line("", x: 324, y: 140, width: 184)], icon: icon)
        for text in ["• c 处理发现的问题", "© 处理发现的问题", "处理发现的问题"] {
            let page = try XCTUnwrap(ChatPage([intro, line(text, y: 140, width: 208)], bitmap: image))
            XCTAssertEqual(page.blocks[1].text, "处理发现的问题")
            XCTAssertEqual(page.blocks[1].marker, "")
            XCTAssertEqual(page.blocks[1].rect.minX, 324, accuracy: 2)
            XCTAssertGreaterThan(page.blocks[1].room.minX, icon.maxX)
        }
        // An ordinary space after a character is not the gap after an icon.
        let spaced = bitmap([intro, line("", x: 319, y: 140, width: 185)], icon: icon)
        let page = try XCTUnwrap(ChatPage([intro, line("第 3 步是处理发现的问题", y: 140, width: 204)], bitmap: spaced))
        XCTAssertEqual(page.blocks[1].rect.minX, 300)
    }

    func testATallIconReadAsABulletIsStillAnIcon() throws {
        let intro = line("I will check these steps before the release of the app", y: 100)
        func block(_ shape: CGRect) throws -> ChatBlock {
            let image = bitmap([intro, line("", x: 319, y: 140, width: 185)], icon: shape)
            return try XCTUnwrap(ChatPage([intro, line("• 打开交接文档", y: 140, width: 204)], bitmap: image)).blocks[1]
        }
        let file = try block(CGRect(x: 301, y: 142, width: 10, height: 13))
        XCTAssertEqual(file.text, "打开交接文档")
        XCTAssertEqual(file.marker, "")
        XCTAssertEqual(file.rect.minX, 319, accuracy: 2)
        XCTAssertNotNil(file.aside)
        let bullet = try block(CGRect(x: 303, y: 146, width: 6, height: 6))
        XCTAssertEqual(bullet.marker, "•")
        XCTAssertNil(bullet.aside)
    }

    func testBoldNumbersAreNoIconsWhileAFileIconReadAsALetterIs() throws {
        let intro = line("I will check these steps before the release of the app", y: 100)
        // "2." in bold is as wide as an icon.
        let number = bitmap(
            [intro, line("", x: 324, y: 140, width: 184)], icon: CGRect(x: 301, y: 142, width: 13, height: 13))
        let list = try XCTUnwrap(ChatPage([intro, line("2. 点击框选回复区", y: 140, width: 208)], bitmap: number))
        XCTAssertEqual(list.blocks[1].marker, "2.")
        XCTAssertEqual(list.blocks[1].text, "点击框选回复区")
        XCTAssertNil(list.blocks[1].aside)

        // The icon of a file link is close to its text, but taller than a capital letter.
        let file = bitmap(
            [intro, line("", x: 319, y: 140, width: 185)], icon: CGRect(x: 301, y: 141, width: 13, height: 15))
        let link = try XCTUnwrap(ChatPage([intro, line("C 打开交接文档", y: 140, width: 204)], bitmap: file))
        XCTAssertEqual(link.blocks[1].text, "打开交接文档")
        XCTAssertEqual(link.blocks[1].rect.minX, 319, accuracy: 2)
        XCTAssertNotNil(link.blocks[1].aside)
        // Selected with the keyboard, the link has a frame.
        let frame = CGRect(x: 297, y: 137, width: 210, height: 23)
        let focused = Bitmap(width: file.width, height: file.height, scale: 1) { pixels in
            for i in pixels.indices { pixels[i] = file.pixels[i] }
            for y in Int(frame.minY)..<Int(frame.maxY) {
                for x in Int(frame.minX)..<Int(frame.maxX)
                where !frame.insetBy(dx: 2, dy: 2).contains(CGPoint(x: x, y: y)) {
                    pixels[y * file.width + x] = 0x0060D0
                }
            }
        }
        let framed = try XCTUnwrap(ChatPage([intro, line("C打开交接文档", x: 298, y: 139, width: 206)], bitmap: focused))
        XCTAssertEqual(framed.blocks[1].text, "打开交接文档")
        let letter = bitmap(
            [intro, line("", x: 316, y: 140, width: 188)], icon: CGRect(x: 301, y: 144, width: 11, height: 11))
        let plan = try XCTUnwrap(ChatPage([intro, line("A 方案需要先改配置", y: 140, width: 204)], bitmap: letter))
        XCTAssertEqual(plan.blocks[1].text, "A 方案需要先改配置")
    }

    func testTheRestOfAParagraphBelowTheHeaderIsNotReadAlone() throws {
        let lines = [
            line("这一段的开头已经滚动到标题栏后面，看不到完整的内容，只剩下", y: 36), line("最后半句话还在外面。", y: 60, width: 180),
            line("这一段是完整的，应该正常翻译。", y: 110, width: 260),
        ]
        let page = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines)))
        XCTAssertEqual(page.blocks.map(\.text), ["这一段是完整的，应该正常翻译。"])
    }

    func testAHyphenAtTheEndOfARowStaysWithTheNextRow() throws {
        let lines = [
            line("The old settings had replaced the model, now it uses gpt-", y: 100),
            line("6.1-terra again after a restart.", y: 126, width: 260),
        ]
        let page = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines)))
        XCTAssertEqual(
            page.blocks.map(\.text),
            ["The old settings had replaced the model, now it uses gpt-6.1-terra again after a restart."])
    }

    func testLinesAreExactCopiesOfTheWindow() throws {
        let lines = [
            line("The build finished successfully, but two tests are still", y: 100),
            line("failing on macOS.", y: 126, width: 150),
        ]
        let image = bitmap(lines)
        let block = try XCTUnwrap(ChatPage(lines, bitmap: image)).blocks[0]
        XCTAssertEqual(block.lines.count, 2)
        for (copy, line) in zip(block.lines, lines) {
            let frame = copy.frame.offsetBy(dx: 0, dy: block.rect.minY)
            XCTAssertTrue(line.box.insetBy(dx: -1, dy: -1).contains(frame))
            XCTAssertGreaterThan(frame.width, line.box.width - 6)
            XCTAssertGreaterThan(frame.height, line.box.height - 3)
            let rows = Int(frame.minY)..<Int(frame.maxY)
            XCTAssertEqual(
                copy.pixels,
                rows.flatMap { image.pixels[($0 * width + Int(frame.minX))..<($0 * width + Int(frame.maxX))] })
            XCTAssertEqual(copy.image()?.width, Int(frame.width))
        }
    }

    func testAnotherThemeIsReadAgain() throws {
        let light = bitmap(threeLines)
        let dark = Bitmap(width: light.width, height: light.height, scale: 1) { pixels in
            for i in pixels.indices { pixels[i] = 0xFFFFFF - light.pixels[i] }
        }
        let page = try XCTUnwrap(ChatPage(threeLines, bitmap: light))
        XCTAssertEqual(page.match(dark).offsets, [nil, nil, nil])
        let next = try XCTUnwrap(ChatPage(threeLines, bitmap: dark)).continuing(page, page.match(dark))
        XCTAssertEqual(next.blocks.map(\.background), [0, 0, 0])
    }

    func testSidebarHeaderComposerAndCodeAreNeverBlocks() throws {
        let lines = [
            line("Private chat title in header", y: 12), line("Fix the login problem", x: 16, y: 100, width: 180),
            line("Weekly report for the team", x: 16, y: 130, width: 180),
            line("I found the cause of the duplicate requests.", y: 100, width: 400),
            line("let total = items.reduce（0，+）", y: 200, width: 260),
            line("git status and then commit", y: 230, width: 220),
            line("Sources/SuiYi/AppModel.swift", y: 260, width: 220),
            line("My unsent draft must stay private", y: 712, width: 300),
            line("Model selector and other controls", y: 770, width: 300),
        ]
        let page = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines)))
        XCTAssertEqual(page.blocks.map(\.text), ["I found the cause of the duplicate requests."])
    }

    func testADraftIsNeverReadWhereverItIs() throws {
        let message = line("I found the cause of the duplicate requests.", y: 100, width: 400)
        let draft = [
            line("A tall unsent draft starts up here", y: 360, width: 300),
            line("and it ends near the bottom edge", y: 712, width: 300),
        ]
        /// Boxes from top to bottom as they would be drawn by the client.
        func page(_ boxes: [CGRect], editor: CGRect? = nil) throws -> ChatPage? {
            let plain = bitmap([message] + draft, composer: false)
            let image = Bitmap(width: width, height: height, scale: 1) { pixels in
                for i in pixels.indices { pixels[i] = plain.pixels[i] }
                for box in boxes {
                    for x in Int(box.minX)..<Int(box.maxX) {
                        for y in [Int(box.minY), Int(box.maxY)] { pixels[y * width + x] = 0xDDDDDD }
                    }
                }
            }
            return ChatPage([message] + draft, bitmap: image, editor: editor)
        }
        let tall = CGRect(x: 288, y: 340, width: 624, height: 420)
        XCTAssertEqual(try page([tall])?.blocks.map(\.text), [message.text])
        // With large round corners, the straight borders begin right of the text.
        let round = CGRect(x: 318, y: 340, width: 564, height: 420)
        XCTAssertEqual(try page([round])?.blocks.map(\.text), [message.text])
        // A card right above the input is a part of the conversation.
        let card = [CGRect(x: 318, y: 660, width: 564, height: 34), CGRect(x: 318, y: 700, width: 564, height: 60)]
        XCTAssertEqual(try page(card)?.blocks.count, 2)
        // An attachment inside the draft is not its border, also where it is almost as wide.
        XCTAssertEqual(
            try page([tall, CGRect(x: 300, y: 600, width: 600, height: 60)])?.blocks.map(\.text), [message.text])
        // The system reports a taller input than the visible box.
        let low = CGRect(x: 288, y: 700, width: 624, height: 60)
        XCTAssertEqual(
            try page([low], editor: CGRect(x: 300, y: 350, width: 600, height: 390))?.blocks.map(\.text), [message.text]
        )
        // No box, a box in the middle as on a start page, only its lower border, or the pane below a chat.
        XCTAssertNil(try page([]))
        XCTAssertNil(try page([CGRect(x: 288, y: 340, width: 624, height: 200)]))
        XCTAssertNil(try page([CGRect(x: 288, y: 0, width: 624, height: 760)]))
        XCTAssertNil(try page([CGRect(x: 100, y: 560, width: 880, height: 220)]))
    }

    private let three = [
        ("I found the cause of the duplicate requests.", 200, 400), ("The retry logic is missing a guard.", 260, 300),
        ("Do you want me to fix it now?", 320, 240),
    ]
    private var threeLines: [OCRLine] { three.map { line($0.0, y: CGFloat($0.1), width: CGFloat($0.2)) } }

    func testParagraphsFollowScrollingAndOnlyChangedOnesAreDropped() throws {
        let lines = threeLines
        let page = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines)))
        XCTAssertTrue(page.match(bitmap(lines)).isUnchanged)

        // A timer below the text changes pixels, but no paragraph needs another reading.
        let timer = page.match(bitmap(lines + [line("12s", y: 600, width: 30)]))
        XCTAssertFalse(timer.isUnchanged)
        XCTAssertFalse(timer.isDisturbed)
        XCTAssertEqual(timer.offsets, [0, 0, 0])

        let moved = page.match(bitmap(lines, shift: -40))
        XCTAssertTrue(moved.isDisturbed)
        XCTAssertEqual(moved.offsets, [-40, -40, -40])

        var growing = lines
        growing[2] = line("Do you want me to fix it now, or wait?", y: 320, width: 330)
        XCTAssertEqual(page.match(bitmap(growing)).offsets, [0, 0, nil])

        let other = [line("Another conversation with other text in it", y: 180, width: 500)]
        XCTAssertEqual(page.match(bitmap(other)).offsets, [nil, nil, nil])
    }

    func testParagraphsStayInPlaceWhenARowBetweenThemOpens() throws {
        let lines = threeLines
        let page = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines)))
        let open = Bitmap(width: width, height: height, scale: 1) { pixels in
            let copy = self.bitmap(lines).pixels
            _ = pixels.update(from: copy)
            for y in 240..<600 { for x in 0..<self.width { pixels[y * self.width + x] = 0xFFFFFF } }
            for y in 240..<400 {
                for x in 0..<self.width { pixels[(y + 90) * self.width + x] = copy[y * self.width + x] }
            }
        }
        XCTAssertEqual(page.match(open).offsets, [0, 90, 90])
    }

    func testHoverAndSelectionColoursAreNotAChangeOfText() throws {
        let lines = threeLines
        let first = bitmap(lines)
        let page = try XCTUnwrap(ChatPage(lines, bitmap: first))
        let hover = Bitmap(width: width, height: height, scale: 1) { pixels in
            _ = pixels.update(from: first.pixels)
            for y in 250..<290 {
                for x in 290..<900 {
                    let i = y * self.width + x
                    pixels[i] = pixels[i] == 0xFFFFFF ? 0xF0F0F0 : 0x606060
                }
            }
            // An arrow appears beside the text.
            for y in 265..<273 { for x in 608..<613 { pixels[y * self.width + x] = 0x606060 } }
        }
        let match = page.match(hover)
        XCTAssertEqual(match.offsets, [0, 0, 0])
        XCTAssertFalse(match.isUnchanged)

        // Another reading of the hovered page must not change anything about the paragraph.
        var again = lines
        again[1] = line("The retry Iogic is missing a guard.", y: 261, width: 301)
        let next = try XCTUnwrap(ChatPage(again, bitmap: hover)).continuing(page, match)
        XCTAssertEqual(next.blocks, page.blocks)
    }

    func testSpaceBesideTextIsUsedOnceItIsEmpty() throws {
        let lines = threeLines
        // While the reply appeared, something was beside the second paragraph.
        let busy = bitmap(lines, icon: CGRect(x: 640, y: 262, width: 30, height: 14))
        let page = try XCTUnwrap(ChatPage(lines, bitmap: busy))
        XCTAssertLessThan(page.blocks[1].room.maxX, 645)
        let done = bitmap(lines)
        let next = try XCTUnwrap(ChatPage(lines, bitmap: done)).continuing(page, page.match(done))
        XCTAssertEqual(next.blocks[1].room.maxX, next.blocks[0].room.maxX, accuracy: 4)
        XCTAssertEqual(next.blocks[1].rect, page.blocks[1].rect)
    }

    func testADifferentNumberIsADifferentText() {
        XCTAssertTrue(Prose.isSame("The retry logic is missing a guard.", "The retry Iogic is missing a guard."))
        XCTAssertFalse(Prose.isSame("98 tests passed without errors", "99 tests passed without errors"))
        XCTAssertFalse(Prose.isSame("The build finished", "Do you want me to fix it now?"))
    }

    func testParagraphsThatScrolledAwayAreKeptAndCutOnesAreNotRead() throws {
        let lines = threeLines
        let page = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines)))
        let scrolled = bitmap(lines, shift: -165)
        let match = page.match(scrolled)
        XCTAssertEqual(match.offsets, [-165, -165, -165])
        let rest = lines.dropFirst().map {
            OCRLine(text: $0.text, confidence: 1, box: $0.box.offsetBy(dx: 0, dy: -165))
        }
        let next = try XCTUnwrap(ChatPage(rest, bitmap: scrolled)).continuing(page, match)
        var expected = page.blocks.map { $0.moved(by: -165) }
        // More of the empty page below came into sight.
        expected[2].spare = page.blocks[2].spare
        XCTAssertEqual(next.blocks, expected)
        let back = next.match(bitmap(lines))
        XCTAssertEqual(back.offsets, [165, 165, 165])
        // Scrolled back, that space is only hidden. The arrangement must not change.
        let again = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines))).continuing(next, back)
        XCTAssertEqual(again.blocks, expected.map { $0.moved(by: 165) })

        // The first row touches the edge, so its paragraph may have begun above it.
        let cut = [line("the rest of a sentence that began above", y: 50)] + lines
        XCTAssertEqual(try XCTUnwrap(ChatPage(cut, bitmap: bitmap(cut))).blocks.count, 3)
    }

    func testParagraphsKeepTheirPlaceWhileNoneOfThemIsInSight() throws {
        let page = try XCTUnwrap(ChatPage(threeLines, bitmap: bitmap(threeLines)))
        // Scrolled by more than a screen, only other text is visible.
        let other = [line("Another part of the same conversation", y: 180, width: 500)]
        let far = bitmap(other)
        let match = page.match(far, moved: -900)
        XCTAssertEqual(match.offsets, [-900, -900, -900])
        XCTAssertEqual(match.shift, -900)
        let next = try XCTUnwrap(ChatPage(other, bitmap: far)).continuing(page, match)
        XCTAssertEqual(next.blocks.map(\.text), threeLines.map(\.text) + other.map(\.text))
        XCTAssertEqual(next.match(bitmap(threeLines), moved: 900).offsets.prefix(3), [900, 900, 900])
        // Text that is not at its expected place has changed.
        XCTAssertEqual(page.match(bitmap(threeLines), moved: -10).offsets, [0, 0, 0])
        XCTAssertEqual(page.match(far, moved: -30).offsets, [nil, nil, nil])

        // Scrolling back, the paragraphs appear where they are expected, unless something above them closed.
        let away = next.match(far)
        XCTAssertNil(away.checked(by: next.match(far, moved: 0)))
        let back = try XCTUnwrap(away.checked(by: next.match(bitmap(threeLines), moved: 900)))
        XCTAssertEqual(back.offsets, [0, 0, 0, 0])
        let closed = try XCTUnwrap(away.checked(by: next.match(bitmap(threeLines, shift: -25), moved: 900)))
        XCTAssertEqual(closed.offsets, [nil, nil, nil, 0])
        // What was in sight before may be below the pointer or a button for a moment.
        XCTAssertNil(page.match(bitmap(threeLines)).checked(by: page.match(far, moved: 0)))
    }

    func testParagraphsWithTextBelowThemAreFoundAgainAfterScrollingBack() throws {
        let below = [CGFloat(260), 320, 380].map { line("More text below these paragraphs", y: $0, width: 500) }
        let top = threeLines + below
        let page = try XCTUnwrap(ChatPage(top, bitmap: bitmap(top)))
        let other = [line("Another part of the same conversation", y: 180, width: 500)]
        let next = try XCTUnwrap(ChatPage(other, bitmap: bitmap(other)))
            .continuing(page, page.match(bitmap(other), moved: -900))
        XCTAssertEqual(next.blocks.count, page.blocks.count + 1)
        let match = next.match(bitmap(top), moved: 900)
        XCTAssertEqual(match.offsets, next.blocks.map { _ in 900 })
    }

    func testNumberOfAListIsNoTextHoweverItsDotIsRead() throws {
        for dot in [".", "．"] {
            let lines = [
                line("I will check these steps before the release of the app", y: 100),
                line("3\(dot) Select the reply and confirm the translation", y: 160, width: 400),
            ]
            let block = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines))?.blocks.last)
            XCTAssertEqual(block.text, "Select the reply and confirm the translation")
            XCTAssertEqual(block.marker, "3.")
        }
    }

    func testSpinnerBesideTextDoesNotHideOrResendIt() throws {
        let step = [line("I found the cause of the duplicate requests.", x: 340, y: 200, width: 400)]
        let first = bitmap(step + [line("a", x: 300, y: 200, width: 18)])
        let next = bitmap(step + [line("b", x: 304, y: 200, width: 12)])
        let page = try XCTUnwrap(ChatPage(step + [line("Another paragraph below it", y: 300)], bitmap: first))
        XCTAssertEqual(page.match(next).offsets.first, 0)
    }

    func testRowsWithAnArrowKeepTheSpaceBesideThem() throws {
        let intro = line("I will check these steps before the release of the app", y: 100)
        let arrow = CGRect(x: 508, y: 145, width: 5, height: 9)
        let row = [intro, line("", y: 140, width: 200)]
        for text in ["Ran 2 commands in the project", "Ran 2 commands in the project >"] {
            let page = try XCTUnwrap(
                ChatPage([intro, line(text, y: 140, width: 213)], bitmap: bitmap(row, icon: arrow)))
            XCTAssertEqual(page.blocks[1].text, "Ran 2 commands in the project")
            XCTAssertEqual(page.blocks[1].rect.maxX, 500, accuracy: 2)
            XCTAssertGreaterThan(try XCTUnwrap(page.blocks[1].aside).lowerBound, arrow.maxX)
            let copy = try XCTUnwrap(page.blocks[1].arrow).frame.offsetBy(dx: 0, dy: page.blocks[1].rect.minY)
            XCTAssertTrue(copy.contains(arrow) && copy.width == arrow.width)
        }
        XCTAssertNil(try XCTUnwrap(ChatPage(row.dropLast(), bitmap: bitmap(row))).blocks[0].aside)
    }

    func testBubbleMayGrowOverTheEmptyPageBesideIt() throws {
        let lines = [
            line("I will check these steps before the release of the app", y: 100),
            line("先不要改代码，先解释原因", x: 640, y: 200, width: 160),
        ]
        let page = try XCTUnwrap(
            ChatPage(lines, bitmap: bitmap(lines, bubble: CGRect(x: 624, y: 186, width: 252, height: 46))))
        XCTAssertNil(page.blocks[0].bubble)
        let bubble = try XCTUnwrap(page.blocks[1].bubble)
        XCTAssertEqual(bubble.rect.minX, 624, accuracy: 1)
        XCTAssertEqual(bubble.rect.maxX, 876, accuracy: 1)
        XCTAssertEqual(bubble.rect.maxY, 232, accuracy: 1)
        XCTAssertEqual(bubble.start, 300)
        XCTAssertGreaterThan(bubble.below, 10)
        XCTAssertTrue(bubble.isTop && bubble.isBottom)
    }

    func testHeaderSpaceStaysClearOfTitlesAndButtons() throws {
        func space(_ marks: [CGRect], near x: CGFloat? = nil, page: UInt32 = 0xFFFFFF) throws -> (CGFloat, Bool)? {
            let bitmap = Bitmap(width: width, height: height, scale: 1) { pixels in
                pixels.update(repeating: page)
                for mark in marks {
                    for y in Int(mark.minY)..<Int(mark.maxY) {
                        for x in Int(mark.minX)..<Int(mark.maxX) { pixels[y * width + x] = 0x808080 }
                    }
                }
            }
            let empty = try XCTUnwrap(
                ChatLine(text: "", frame: CGRect(x: 0, y: 0, width: 1, height: 1), width: 1, pixels: [0]).image())
            return PageFrame(image: empty, bitmap: bitmap)
                .headerSpace(for: CGSize(width: 136, height: 24), y: 10, near: x).map { ($0.x, $0.isDark) }
        }
        XCTAssertEqual(try space([])?.0, 432)
        XCTAssertEqual(try space([])?.1, false)
        XCTAssertEqual(try space([], page: 0x202020)?.1, true)
        // It moves beside a long title and stays there while that place is blank.
        let title = CGRect(x: 300, y: 14, width: 180, height: 16)
        let x = try XCTUnwrap(try space([title])).0
        XCTAssertGreaterThanOrEqual(x, title.maxX + 8)
        XCTAssertEqual(try space([], near: x)?.0, x)
        XCTAssertNil(try space([CGRect(x: 0, y: 14, width: 1000, height: 16)]))
    }

    func testDisclosureArrowIsNotPartOfTheText() throws {
        let lines = [line("Checked the settings and read four files >", y: 100)]
        let block = try XCTUnwrap(ChatPage(lines, bitmap: bitmap(lines))?.blocks.first)
        XCTAssertEqual(block.text, "Checked the settings and read four files")
        XCTAssertLessThan(block.rect.maxX, 880)
    }

    func testSentencesWithPathsAreTranslatedButPathsAndCommandsAreNot() {
        XCTAssertTrue(Prose.isTranslatable("如果没有它，点 + 选择 /Users/me/Developer/翻译助手/dist/随译.app。"))
        XCTAssertTrue(Prose.isTranslatable("Open /Users/me/a/b/c/d.txt and check the log"))
        XCTAssertFalse(Prose.isTranslatable("Sources/A/One.swift Sources/B/Two.swift Sources/C/Three.swift"))
        XCTAssertFalse(Prose.isTranslatable("/Users/me/Developer/翻译助手/dist/随译.app"))
        XCTAssertFalse(Prose.isTranslatable("cp -R dist/a/b.app /Applications/Utilities/b.app"))
        XCTAssertFalse(Prose.isTranslatable("git add Sources/A/One.swift and more files here"))
    }
}
