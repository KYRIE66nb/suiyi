import AppKit
import XCTest

@testable import RegionKit
@testable import SuiYi
@testable import Translation

/// A synthetic chat that scrolls. Its images go through real recognition, layout and drawing.
private final class Chat: @unchecked Sendable {
    static let size = CGSize(width: 1000, height: 640)
    static let viewport = 48..<540
    private let lock = NSLock()
    private var place = 0
    private var title = "Step"

    var top: Int {
        get { lock.withLock { place } }
        set { lock.withLock { place = newValue } }
    }
    func open(_ other: String) { lock.withLock { title = other } }

    private func text(_ i: Int, _ title: String) -> String {
        i % 2 == 0
            ? "\(title) \(i + 1). The build finished successfully, but two tests are still failing on macOS and need another look before the release."
            : "第 \(i + 1) 步，已经检查了三个文件，没有发现其他调用方，下一步是补充测试，然后运行一次完整的检查再提交，确认没有问题。"
    }

    func image() throws -> CGImage { try XCTUnwrap(try draw(nil, bytesPerRow: 0).makeImage()) }

    private func draw(_ data: UnsafeMutableRawPointer?, bytesPerRow: Int) throws -> CGContext {
        let (top, title) = lock.withLock { (self.place, self.title) }
        let context = try XCTUnwrap(
            CGContext(
                data: data, width: Int(Self.size.width), height: Int(Self.size.height), bitsPerComponent: 8,
                bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.translateBy(x: 0, y: Self.size.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        NSColor.white.setFill()
        CGRect(origin: .zero, size: Self.size).fill()
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 22
        style.maximumLineHeight = 22
        for i in 0..<40 {
            let y = 70 + 78 * CGFloat(i) - CGFloat(top)
            guard y > -80, y < Self.size.height else { continue }
            NSAttributedString(
                string: text(i, title),
                attributes: [
                    .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor(white: 0.12, alpha: 1),
                    .paragraphStyle: style,
                ]
            ).draw(with: CGRect(x: 160, y: y, width: 680, height: 60), options: .usesLineFragmentOrigin)
        }
        NSColor.white.setFill()
        CGRect(x: 0, y: 0, width: 1000, height: 48).fill()
        CGRect(x: 0, y: 540, width: 1000, height: 100).fill()
        NSColor(white: 0.85, alpha: 1).setStroke()
        NSBezierPath(rect: CGRect(x: 140.5, y: 540.5, width: 720, height: 60)).stroke()
        return context
    }

    func buffer() throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, Int(Self.size.width), Int(Self.size.height), kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let buffer = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        _ = try draw(CVPixelBufferGetBaseAddress(buffer), bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))
        return buffer
    }
}

final class InlineFollowTests: XCTestCase {
    /// Far outside of any screen, so that running the tests shows nothing.
    private let window = PageWindow(id: 0, frame: CGRect(x: -9000, y: 100, width: 1000, height: 640))

    @MainActor private func mode(_ chat: Chat, _ style: InlineStyle) async throws -> InlineMode {
        let engine = TranslationEngine(
            fetch: { request in
                let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
                let input = (body?["messages"] as? [[String: String]])?.last?["content"] ?? ""
                let output = input.split(separator: "\n").map { line -> String in
                    let marker = line.prefix { $0 != " " }
                    return Segments.isChinese(String(line))
                        ? "\(marker) Three files have been checked and no other callers were found. Tests come next."
                        : "\(marker) 构建已成功完成，但在 macOS 上仍有两项测试失败，发布前需要再检查一次。"
                }.joined(separator: "\n")
                let reply = ["choices": [["finish_reason": "stop", "message": ["content": output]]]]
                return (
                    try JSONSerialization.data(withJSONObject: reply),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                )
            }, lookup: { _ in nil })
        let model = AppModel(defaults: nil, foreground: { nil }, engine: engine)
        let profile = ModelProfile(name: "Local", baseURL: "http://127.0.0.1:9/v1", model: "synthetic")
        model.prefs.profiles = [profile]
        model.activate(profile)
        model.inlineStyle = style
        let mode = InlineMode(model: model, reader: PageReader { _ in try chat.image() })
        for _ in 0..<20 where mode.overlay.view.visibleSections().count < 3 {
            await mode.update(window, pid: getpid())
            try await Task.sleep(for: .milliseconds(60))
        }
        XCTAssertGreaterThanOrEqual(mode.overlay.view.visibleSections().count, 3)
        return mode
    }

    /// What is on the screen between the header and the input, one hash for each row of the page.
    @MainActor private func rows(_ mode: InlineMode, _ chat: Chat) throws -> [Int: Int] {
        let (width, height) = (Int(Chat.size.width), Int(Chat.size.height))
        let page = try chat.image()
        CATransaction.flush()
        var pixels = [UInt32](repeating: 0, count: width * height)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(
                CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            context.draw(page, in: CGRect(origin: .zero, size: Chat.size))
            guard mode.overlay.panel.isVisible else { return }
            context.translateBy(x: 0, y: Chat.size.height)
            context.scaleBy(x: 1, y: -1)
            try XCTUnwrap(mode.overlay.view.layer).render(in: context)
        }
        return pixels.withUnsafeBytes { bytes in
            Dictionary(
                uniqueKeysWithValues: Chat.viewport.map { y in
                    var hasher = Hasher()
                    hasher.combine(
                        bytes: UnsafeRawBufferPointer(rebasing: bytes[(y * width * 4)..<((y + 1) * width * 4)]))
                    return (y + chat.top, hasher.finalize())
                })
        }
    }

    private func share(_ a: [Int: Int], _ b: [Int: Int]) -> Double {
        let both = a.keys.filter { b[$0] != nil }
        return Double(both.filter { a[$0] == b[$0] }.count) / Double(max(1, both.count))
    }

    @MainActor private func check(_ style: InlineStyle) async throws {
        let chat = Chat()
        let mode = try await mode(chat, style)
        let view = mode.overlay.view
        let still = try rows(mode, chat)

        // The first image takes a moment. Until then the page stands still together with its translations.
        mode.scroll(hasMoved: true)
        XCTAssertTrue(view.isReflecting && mode.overlay.panel.isVisible)
        chat.top = 5
        for _ in 0..<100 where mode.stream == nil { try await Task.sleep(for: .milliseconds(5)) }
        let stream = try XCTUnwrap(mode.stream)
        chat.top = 0
        XCTAssertEqual(share(try rows(mode, chat), still), 1)

        /// Text and translation stay at the same place of the page in each image.
        func move(by step: Int) async throws {
            let before = try rows(mode, chat)
            let count = view.visibleSections().count
            chat.top += step
            stream.receive(try chat.buffer())
            try await Task.sleep(for: .milliseconds(5))
            XCTAssertTrue(view.isReflecting && mode.overlay.panel.isVisible, "\(style) \(chat.top)")
            XCTAssertEqual(view.visibleSections().count, count)
            XCTAssertEqual(share(try rows(mode, chat), before), 1, "\(style) \(chat.top)")
        }
        for step in [3, 17, 60, 120, 9, -40, -150] { try await move(by: step) }
        XCTAssertEqual(chat.top, 19)
        XCTAssertEqual(share(try rows(mode, chat), still), 1)

        // Text that comes into sight is read and translated while the page still moves.
        for _ in 0..<10 {
            for step in [40, 35] { try await move(by: step) }
            await mode.update(window, pid: getpid())
        }
        XCTAssertGreaterThan(chat.top, Chat.viewport.count)
        let seen = view.visibleSections().filter { section, dy in
            section.frame.minY + dy + CGFloat(view.moved) > 48 && section.frame.maxY + dy + CGFloat(view.moved) < 540
        }
        XCTAssertGreaterThanOrEqual(seen.count, 2, "\(style)")

        // At rest, the window itself is visible again. Nothing jumps.
        let moving = try rows(mode, chat)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(view.isReflecting)
        XCTAssertTrue(mode.overlay.panel.isVisible)
        XCTAssertEqual(share(try rows(mode, chat), moving), 1)

        // Back at the beginning, the translations are there at once.
        while chat.top > 0 { try await move(by: -min(90, chat.top)) }
        // The last paragraph of the first screen moved by a point, since it has another one below it now.
        let last = 70 + 78 * 5 - 8
        XCTAssertEqual(share(try rows(mode, chat).filter { $0.key < last }, still), 1, "\(style)")

        // Another conversation has no known position, so no translation covers it.
        try await Task.sleep(for: .milliseconds(300))
        chat.open("Another chat with other")
        chat.top = 2011
        stream.receive(try chat.buffer())
        try await Task.sleep(for: .milliseconds(5))
        XCTAssertFalse(mode.overlay.panel.isVisible)
        mode.overlay.hide()
        mode.switcher.hide()
    }

    /// Reading and layout take several images. What is drawn meanwhile must belong to its own paragraph.
    @MainActor func testTranslationsStayAtTheirParagraphsWhileOthersArePrepared() async throws {
        let chat = Chat()
        let mode = try await mode(chat, .both)
        let view = mode.overlay.view
        mode.scroll(hasMoved: true)
        for _ in 0..<100 where mode.stream == nil { try await Task.sleep(for: .milliseconds(5)) }
        let stream = try XCTUnwrap(mode.stream)
        // Drawn before, as the main thread has nothing else to do while a real page scrolls.
        let images = try (1...50).map { i in
            chat.top = 50 * i
            return (chat.top, try chat.buffer())
        }
        let reading = Task {
            while !Task.isCancelled {
                await mode.update(window, pid: getpid())
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        defer { reading.cancel() }

        var highest = 0
        func check(_ top: Int) {
            for (section, dy) in view.visibleSections() {
                let block = view.page.items[section.members[0]].block
                // The first row, with the number, may have been out of sight.
                guard let number = Int(block.text.drop { !$0.isNumber }.prefix { $0.isNumber }) else { continue }
                let place = CGFloat(70 + 78 * (number - 1) - top)
                XCTAssertEqual(block.rect.minY + dy + view.moved, place, accuracy: 12, "\(top): \(number)")
                highest = max(highest, number)
            }
        }
        for (top, image) in images + images.reversed() {
            await Task.detached { stream.receive(image) }.value
            // The wheel sends events at any time, also between two steps of the preparation.
            let end = Date().addingTimeInterval(0.02)
            while Date() < end {
                mode.scroll(hasMoved: true)
                check(top)
                await Task.yield()
            }
        }
        XCTAssertGreaterThan(highest, 12)
        mode.overlay.hide()
        mode.switcher.hide()
    }

    /// A page that moves slowly is not read again for a while. Translations that arrive meanwhile appear anyway.
    @MainActor func testTranslationsAppearBeforeTheNextReading() async throws {
        let chat = Chat()
        let mode = try await mode(chat, .both)
        let view = mode.overlay.view
        mode.scroll(hasMoved: true)
        for _ in 0..<100 where mode.stream == nil { try await Task.sleep(for: .milliseconds(5)) }
        let stream = try XCTUnwrap(mode.stream)
        func move(by step: Int) async throws {
            chat.top += step
            stream.receive(try chat.buffer())
            try await Task.sleep(for: .milliseconds(5))
            await mode.update(window, pid: getpid())
        }
        let known = mode.translations.count
        for _ in 0..<10 where mode.translations.count == known {
            try await move(by: 75)
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThan(mode.translations.count, known)
        let count = view.visibleSections().count
        try await move(by: 5)
        XCTAssertGreaterThan(view.visibleSections().count, count)
        mode.overlay.hide()
        mode.switcher.hide()
    }

    @MainActor func testBothLanguagesStayInPlaceWhileScrolling() async throws { try await check(.both) }
    @MainActor func testOneLanguageStaysInPlaceWhileScrolling() async throws { try await check(.chinese) }
}
