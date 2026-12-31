import AppKit
import ScreenCaptureKit
import Vision

public struct PageWindow: Equatable, Sendable {
    public let id: CGWindowID
    /// Global points with a top-left origin.
    public let frame: CGRect

    /// The front-most ordinary window of a process. Pop-ups and tool windows are too small to hold a chat.
    public static func front(pid: pid_t) -> PageWindow? {
        let rows =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for row in rows
        where row[kCGWindowOwnerPID as String] as? pid_t == pid && row[kCGWindowLayer as String] as? Int == 0 {
            guard let id = row[kCGWindowNumber as String] as? CGWindowID,
                let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds), frame.width >= 480, frame.height >= 360
            else { continue }
            return PageWindow(id: id, frame: frame)
        }
        return nil
    }
}

public struct PageFrame: @unchecked Sendable {
    public let image: CGImage
    public let bitmap: Bitmap

    public var rows: [UInt64] { bitmap.rowHashes(0..<bitmap.width) }

    /// Blank space in the header of the window, as near to its middle as possible. `x` is the current
    /// place, which stays the same while it is blank.
    public func headerSpace(for size: CGSize, y: CGFloat, near x: CGFloat?) -> (x: CGFloat, isDark: Bool)? {
        let width = CGFloat(bitmap.width) / bitmap.scale
        let rows = bitmap.rows((y - 2)...(y + size.height + 2))
        let middle = ((width - size.width) / 2).rounded()
        let steps = stride(from: 8, to: max(8, middle - 8), by: 8).flatMap { [middle + $0, middle - $0] }
        for x in [x, middle].compactMap({ $0 }) + steps where x >= 8 && x + size.width + 8 <= width {
            let columns = bitmap.columns((x - 8)...(x + size.width + 8))
            let color = bitmap.pixels[rows.lowerBound * bitmap.width + columns.lowerBound]
            if bitmap.isFlat(columns: columns, rows: rows, color: color) {
                return (x, Bitmap.difference(color, 0) < 128)
            }
        }
        return nil
    }
}

/// Captures one window and recognises its text on this Mac. Images stay in memory.
public actor PageReader {
    private var source: (window: PageWindow, filter: SCContentFilter)?
    /// Images for tests, which then also supply those of a stream.
    private let sample: (@Sendable (PageWindow) async throws -> CGImage)?

    public init() { sample = nil }
    init(sample: @escaping @Sendable (PageWindow) async throws -> CGImage) { self.sample = sample }

    public func capture(_ window: PageWindow) async throws -> PageFrame {
        if let sample {
            let image = try await sample(window)
            return PageFrame(image: image, bitmap: try Bitmap(image, scale: CGFloat(image.width) / window.frame.width))
        }
        let (filter, config) = try await setup(window)
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            source = nil
            throw RegionReader.hasPermission ? RegionError.capture : RegionError.permission
        }
        return PageFrame(image: image, bitmap: try Bitmap(image, scale: CGFloat(filter.pointPixelScale)))
    }

    /// Follows a page from the place where `match` found it. The caller must stop the stream.
    public func follow(
        _ page: ChatPage, _ match: ChatPage.Match, position: CGFloat, in window: PageWindow,
        changed: @escaping @MainActor () -> Void
    ) async throws -> PageStream {
        let stream = PageStream(page, match, position: position, changed: changed)
        if sample == nil {
            let (filter, config) = try await setup(window)
            try await stream.start(filter, config)
        }
        return stream
    }

    public nonisolated func copy(_ frame: LiveFrame) async throws -> PageFrame { try frame.page() }

    /// Takes a few milliseconds, which would be visible on the main thread while a page moves.
    public nonisolated func match(_ page: ChatPage, _ frame: PageFrame, moved: CGFloat?) async -> ChatPage.Match {
        page.match(frame.bitmap, moved: moved)
    }

    private func setup(_ window: PageWindow) async throws -> (SCContentFilter, SCStreamConfiguration) {
        if source?.window != window {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let match = content.windows.first(where: { $0.windowID == window.id }) else {
                throw RegionError.window
            }
            source = (window, SCContentFilter(desktopIndependentWindow: match))
        }
        guard let filter = source?.filter else { throw RegionError.window }
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * scale)
        config.height = Int(window.frame.height * scale)
        config.showsCursor = false
        // Lines are drawn again elsewhere in the window, so their colours must be known exactly.
        config.colorSpaceName = CGColorSpace.sRGB
        config.ignoreShadowsSingleWindow = true
        return (filter, config)
    }

    /// `previous` narrows recognition to the known conversation column, which is about four times faster.
    /// Not isolated, so that recognition does not delay the start of a stream.
    public nonisolated func read(_ frame: PageFrame, previous: ChatPage?, editor: CGRect?) async throws -> ChatPage? {
        if let column = previous?.column {
            let area = (column.lowerBound - 20)...(column.upperBound + 20)
            let lines = try Self.recognize(frame, columns: area)
            // Several rows touching the border mean that the column moved or became wider.
            let cut = lines.filter { $0.box.minX < area.lowerBound + 4 || $0.box.maxX > area.upperBound - 4 }
            if cut.count < max(2, lines.count / 5), let page = ChatPage(lines, bitmap: frame.bitmap, editor: editor) {
                return page
            }
        }
        let width = CGFloat(frame.bitmap.width) / frame.bitmap.scale
        return ChatPage(try Self.recognize(frame, columns: 0...width), bitmap: frame.bitmap, editor: editor)
    }

    static func recognize(_ frame: PageFrame, columns: ClosedRange<CGFloat>) throws -> [OCRLine] {
        let bitmap = frame.bitmap
        let range = bitmap.columns(columns)
        let area = CGRect(x: range.lowerBound, y: 0, width: range.count, height: bitmap.height)
        guard let image = frame.image.cropping(to: area) else { throw RegionError.capture }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            return OCRLine(
                text: candidate.string, confidence: candidate.confidence,
                box: CGRect(
                    x: (area.minX + box.minX * area.width) / bitmap.scale,
                    y: (1 - box.maxY) * area.height / bitmap.scale,
                    width: box.width * area.width / bitmap.scale, height: box.height * area.height / bitmap.scale))
        }
    }
}
