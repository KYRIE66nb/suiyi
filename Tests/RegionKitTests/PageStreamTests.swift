import CoreVideo
import XCTest

@testable import RegionKit

final class PageStreamTests: XCTestCase {
    /// Rows of a long page as seen through a window. Every third row is blank.
    private func rows(from top: Int, count: Int = 300) -> [UInt64] {
        (top..<(top + count)).map { $0 % 3 == 0 ? 7 : UInt64($0) &* 0x9E37_79B9_7F4A_7C15 }
    }

    func testMovementAddsUpBeyondOneScreen() {
        var tracker = ScrollTracker(rows(from: 3000), rows: 20..<280, position: 0)
        var top = 3000
        for step in [1, 4, 30, 90, 150, 200, 120, 40, 3, 0, 0] + [-2, -60, -210, -90] {
            top += step
            XCTAssertEqual(tracker.follow(rows(from: top)), 3000 - top)
        }
        XCTAssertEqual(tracker.position, -276)
    }

    func testSomethingElseHasNoPositionAndDoesNotLoseThePlace() {
        var tracker = ScrollTracker(rows(from: 100), rows: 0..<300, position: 12)
        XCTAssertNil(tracker.follow(rows(from: 90_000)))
        XCTAssertNil(tracker.follow([UInt64](repeating: 7, count: 300)))
        XCTAssertNil(tracker.follow(rows(from: 100, count: 200)))
        // A few equal rows are not enough.
        XCTAssertNil(tracker.follow(rows(from: 50_000, count: 293) + rows(from: 100, count: 7)))
        XCTAssertEqual(tracker.follow(rows(from: 140)), -28)
    }

    func testRowsOfAStreamAndOfAnImageAreComparable() throws {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 37, 11, kCVPixelFormatType_32BGRA, nil, &made)
        let buffer = try XCTUnwrap(made)
        let bitmap = Bitmap(width: 37, height: 11, scale: 1) { pixels in
            for i in pixels.indices { pixels[i] = UInt32(i * 7919) & 0xFFFFFF }
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<11 {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<37 { row[x] = bitmap.pixels[y * 37 + x] | 0xFF00_0000 }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        XCTAssertEqual(PageStream.hashes(buffer, columns: 3..<30), bitmap.rowHashes(3..<30))
        XCTAssertNil(PageStream.hashes(buffer, columns: 3..<38))
        XCTAssertEqual(try LiveFrame(buffer, scale: 1, position: 0).page().bitmap.pixels, bitmap.pixels)
    }
}
