import CoreMedia
import IOSurface
import ScreenCaptureKit

/// Adds up how far a page moved from one image to the next. Consecutive images share nearly all rows, so
/// this also works where nothing of the first image is left in sight.
struct ScrollTracker {
    /// In pixels, positive if the page moved down.
    private(set) var position: Int
    private let rows: Range<Int>
    private var last: [UInt64]

    init(_ hashes: [UInt64], rows: Range<Int>, position: Int) {
        last = hashes
        self.rows = rows
        self.position = position
    }

    /// Returns nil if the image shows something else. The next one is compared with the last known one again.
    mutating func follow(_ next: [UInt64]) -> Int? {
        guard next.count == last.count else { return nil }
        if next[rows] != last[rows] {
            // A few equal rows may be chance, such as the borders of two boxes.
            guard let found = ChatPage.displacement(from: last, to: next, in: rows), found.votes >= 8 else {
                return nil
            }
            position += found.shift
        }
        last = next
        return position
    }
}

/// One image of a page that is being followed. It stays in the memory of the graphics system until it is needed.
public struct LiveFrame: @unchecked Sendable {
    private let buffer: CVPixelBuffer
    private let scale: CGFloat
    /// How far the page moved, in points. Nil if the image shows something else.
    public let position: CGFloat?
    public var surface: IOSurface? { CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() }

    init(_ buffer: CVPixelBuffer, scale: CGFloat, position: CGFloat?) {
        self.buffer = buffer
        self.scale = scale
        self.position = position
    }

    func page() throws -> PageFrame {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: Data(bytes: base, count: row * height) as CFData),
            let image = CGImage(
                width: CVPixelBufferGetWidth(buffer), height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: row, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw RegionError.capture }
        return PageFrame(image: image, bitmap: try Bitmap(image, scale: scale))
    }
}

/// Images of one window at the rate of the screen, with the position of its page. macOS shows its recording
/// sign meanwhile, so this only runs while a page moves.
public final class PageStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.suiyi.page-stream", qos: .userInteractive)
    private let columns: Range<Int>
    private let scale: CGFloat
    private let changed: @MainActor () -> Void
    /// Only used on `queue`.
    private var tracker: ScrollTracker
    private var stream: SCStream?

    private let lock = NSLock()
    private var newest: LiveFrame?
    private var isAnnounced = false
    private var hasEnded = false

    /// `match` is the position of `page` in the image that it was found in last.
    init(
        _ page: ChatPage, _ match: ChatPage.Match, position: CGFloat, changed: @escaping @MainActor () -> Void
    ) {
        scale = page.scale
        columns = page.columns
        tracker = ScrollTracker(match.hashes, rows: page.rows, position: Int((position * scale).rounded()))
        self.changed = changed
    }

    func start(_ filter: SCContentFilter, _ configuration: SCStreamConfiguration) async throws {
        // The page scrolls as smoothly as the screen allows. Slower screens get fewer images.
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        // The screen, the reader and this object each keep an image for a moment.
        configuration.queueDepth = 6
        let next = SCStream(filter: filter, configuration: configuration, delegate: self)
        try next.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        stream = next
        try await next.startCapture()
    }

    /// Nil until the first image arrived, and after the system ended the stream.
    public var latest: LiveFrame? { lock.withLock { hasEnded ? nil : newest } }

    public func stop() {
        lock.withLock {
            hasEnded = true
            newest = nil
        }
        stream?.stopCapture { _ in }
        stream = nil
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock {
            hasEnded = true
            newest = nil
        }
        announce()
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        // Without an image, nothing changed on the screen.
        if type == .screen, let buffer = sample.imageBuffer { receive(buffer) }
    }

    /// Only called on `queue`.
    func receive(_ buffer: CVPixelBuffer) {
        let position = Self.hashes(buffer, columns: columns).flatMap { tracker.follow($0) }
        let frame = LiveFrame(buffer, scale: scale, position: position.map { CGFloat($0) / scale })
        lock.withLock { if !hasEnded { newest = frame } }
        announce()
    }

    /// Only the newest image matters if the main thread is busy.
    private func announce() {
        let isNew = lock.withLock {
            defer { isAnnounced = true }
            return !isAnnounced
        }
        guard isNew else { return }
        DispatchQueue.main.async {
            self.lock.withLock { self.isAnnounced = false }
            MainActor.assumeIsolated { self.changed() }
        }
    }

    /// The same values as `Bitmap.rowHashes`, without a copy of the image.
    static func hashes(_ buffer: CVPixelBuffer, columns: Range<Int>) -> [UInt64]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer), columns.upperBound <= CVPixelBufferGetWidth(buffer) else {
            return nil
        }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        return (0..<CVPixelBufferGetHeight(buffer)).map { y in
            let pixels = base.advanced(by: y * row).assumingMemoryBound(to: UInt32.self)
            return Bitmap.hash(pixels, columns)
        }
    }
}
