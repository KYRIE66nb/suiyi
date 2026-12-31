import CoreText
import ScreenCaptureKit
import XCTest

@testable import RegionKit

final class RegionTests: XCTestCase {
    private let window = CGRect(x: -1400, y: 100, width: 800, height: 600)
    private let display = CGRect(x: -1600, y: -50, width: 1600, height: 1000)

    func testReverseDragRoundsInwardAndOnlyCapturesRegionOnLeftDisplay() throws {
        guard #available(macOS 14.2, *) else { throw XCTSkip("该系统无法禁用子窗口捕获。") }
        let rect = try CaptureArea.drag(
            from: CGPoint(x: 509.8, y: 270.8),
            to: CGPoint(x: 10.1, y: 20.4), size: window.size)
        XCTAssertEqual(rect, CGRect(x: 11, y: 21, width: 498, height: 249))
        let config = try CaptureArea.configuration(rect: rect, window: window, display: display, scale: 2)
        XCTAssertEqual(config.sourceRect, CGRect(x: 211, y: 171, width: 498, height: 249))
        XCTAssertEqual(config.width, 996)
        XCTAssertEqual(config.height, 498)
        XCTAssertFalse(config.showsCursor)
        XCTAssertFalse(config.includeChildWindows)
    }

    func testNoTinyOutOfWindowOrCrossDisplaySelection() {
        XCTAssertThrowsError(try CaptureArea.drag(from: .zero, to: CGPoint(x: 9, y: 10), size: window.size))
        XCTAssertThrowsError(try CaptureArea.drag(from: .zero, to: CGPoint(x: 300, y: 601), size: window.size))
        let rect = CGRect(x: 100, y: 100, width: 300, height: 200)
        let clipped = CGRect(x: -1420, y: 0, width: 250, height: 800)
        XCTAssertThrowsError(try CaptureArea.configuration(rect: rect, window: window, display: clipped, scale: 1))
        XCTAssertThrowsError(
            try CaptureArea.configuration(
                rect: rect.offsetBy(dx: -101, dy: 0),
                window: window, display: display, scale: 1))
    }

    func testWindowIdentityAndFrontmostChecksDoNotFallBackToMatchingFrame() throws {
        let known = WindowIdentity(pid: 3, id: 14, frame: window, titleHash: 7, bundle: "com.openai.codex")
        let other = WindowIdentity(pid: 3, id: 15, frame: window, titleHash: 7, bundle: "com.openai.codex")
        XCTAssertEqual(try WindowIdentity.choose([known], pid: 3, id: nil, frame: window), known)
        XCTAssertThrowsError(try WindowIdentity.choose([known, other], pid: 3, id: nil, frame: window))
        XCTAssertThrowsError(try WindowIdentity.choose([other], pid: 3, id: 14, frame: window))
        XCTAssertThrowsError(try WindowIdentity.choose([known], pid: 4, id: 14, frame: window))
        XCTAssertThrowsError(try WindowIdentity.choose([known], pid: 3, id: 14, frame: window.insetBy(dx: 2, dy: 0)))
        XCTAssertTrue(WindowIdentity.permits(pid: known.pid, front: 3, caller: 2, continuous: true))
        XCTAssertTrue(WindowIdentity.permits(pid: known.pid, front: 2, caller: 2, continuous: false))
        XCTAssertFalse(WindowIdentity.permits(pid: known.pid, front: 2, caller: 2, continuous: true))
        XCTAssertFalse(WindowIdentity.permits(pid: known.pid, front: 4, caller: 2, continuous: false))
        XCTAssertFalse(WindowIdentity.permits(pid: known.pid, front: nil, caller: 2, continuous: false))
    }

    func testSelectionMaskOnUpperDisplayAndOcclusion() throws {
        let source = CGRect(x: 320, y: -700, width: 660, height: 520)
        XCTAssertEqual(
            CaptureArea.appKitFrame(source, primaryHeight: 900),
            CGRect(x: 320, y: 1080, width: 660, height: 520))
        let overlay = CGRect(x: 360, y: -600, width: 120, height: 100)
        let row: [String: Any] = [
            kCGWindowBounds as String: overlay.dictionaryRepresentation,
            kCGWindowAlpha as String: 1.0, kCGWindowLayer as String: 0,
        ]
        XCTAssertThrowsError(try CaptureArea.checkVisibility(of: source, above: [row]))
        XCTAssertNoThrow(try CaptureArea.checkVisibility(of: window, above: [row]))
        XCTAssertThrowsError(try CaptureArea.checkVisibility(of: source, above: nil))
        XCTAssertThrowsError(try CaptureArea.checkVisibility(of: source, above: [[:]]))
    }

    func testOtherClientCannotUseSelectionEvenWithMatchingPIDAndWindow() {
        let unsupported = WindowIdentity(pid: 3, id: 14, frame: window, titleHash: 7, bundle: "org.unknown.client")
        XCTAssertThrowsError(try WindowIdentity.choose([unsupported], pid: 3, id: 14, frame: window))
    }

    @MainActor
    func testCancelledSelectionCannotStartCaptureWithoutNewUserAction() async {
        let id = WindowIdentity(pid: 3, id: 14, frame: window, titleHash: 7, bundle: "com.openai.codex")
        let reader = RegionReader()
        let old = RegionSelection(
            identity: id, rect: CGRect(x: 0, y: 0, width: 120, height: 150),
            displayID: 23, screen: display, token: UUID())
        reader.cancel()
        do {
            _ = try await reader.read(old)
            XCTFail("A stale selection must fail before checking screen permissions.")
        } catch is CancellationError {} catch {
            XCTFail("Unexpected error for an expired selection.")
        }
    }

    private func line(_ text: String, y: CGFloat, x: CGFloat = 0.08, score: Float = 0.99) -> OCRLine {
        OCRLine(text: text, confidence: score, box: CGRect(x: x, y: y, width: 0.6, height: 0.08))
    }

    func testOnlyUnambiguousAlignedReplyMayOfferFollow() throws {
        let title = line("Claude", y: 0.84)
        let reply = line("I have not changed any files.", y: 0.70)
        let valid = try RegionAnalysis([reply, title], expected: "Claude")
        XCTAssertTrue(valid.result.canFollow)
        XCTAssertNil(valid.result.warning)
        XCTAssertEqual(valid.result.text, "I have not changed any files.")
        let shifted = try RegionAnalysis([line("Claude", y: 0.80), line("I fixed it.", y: 0.66)], expected: "Claude")
        XCTAssertThrowsError(try shifted.verifyLayout(against: valid))
        let updated = try RegionAnalysis([title, line("I found more.", y: 0.70)], expected: "Claude")
        XCTAssertNoThrow(try updated.verifyLayout(against: valid))
        XCTAssertThrowsError(try RegionAnalysis([], expected: "Claude"))
        for suspect in [
            [reply], [title, line("func f() {", y: 0.70)], [title, line("You: Do that.", y: 0.70)],
            [title, line("I am guessing.", y: 0.70, score: 0.37)], [line("Codex", y: 0.84), reply],
            [title, reply, line("This is elsewhere.", y: 0.60, x: 0.35)],
            [title, reply, line("This is my prompt.", y: 0.25)],
            [title, line("api_key = abcdefg", y: 0.70)],
            [title, line("git status", y: 0.70)], [title, line("rm -rf myProject", y: 0.70)],
            [title, line("echo hello", y: 0.70)], [title, line("cargo test", y: 0.70)],
            [title, line("I need a hint.", y: 0.70), line("Reply to Claude", y: 0.56)],
        ] {
            let result = try RegionAnalysis(suspect, expected: "Claude").result
            XCTAssertFalse(result.canFollow)
            XCTAssertNotNil(result.warning)
        }
    }

    private func image(_ string: String) throws -> CGImage {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 720, height: 116, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 720, height: 116))
        let font = CTFontCreateWithName("Helvetica" as CFString, 56, nil)
        let text = NSAttributedString(
            string: string, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        context.textPosition = CGPoint(x: 20, y: 35)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        return try XCTUnwrap(context.makeImage())
    }

    func testIdenticalVisiblePixelsWithDifferentRowPaddingAreDeduplicated() throws {
        func make(padding: UInt8) throws -> CGImage {
            let bytes = Data([10, 30, 50, 255] + Array(repeating: padding, count: 12))
            let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
            return try XCTUnwrap(
                CGImage(
                    width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        }
        XCTAssertEqual(try LocalOCR.pixelDigest(of: make(padding: 0)), try LocalOCR.pixelDigest(of: make(padding: 192)))
    }

    func testVisionRecognizesSyntheticEnglishAndSkipsIdenticalFrames() throws {
        let image = try image("I need a hint.")
        let frame = try LocalOCR.recognize(image, previous: nil, expected: "Codex")
        let hit = try XCTUnwrap(frame)
        XCTAssertTrue(hit.analysis.result.text.lowercased().contains("need a hint"))
        XCTAssertFalse(hit.analysis.result.canFollow)
        XCTAssertNil(try LocalOCR.recognize(image, previous: hit.digest, expected: "Codex"))
        XCTAssertNotNil(try LocalOCR.recognize(self.image("I need a test."), previous: hit.digest, expected: "Codex"))
    }
}
