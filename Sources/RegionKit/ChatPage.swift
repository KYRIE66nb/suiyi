import CoreGraphics
import CoreText
import Foundation

/// Pixels of one captured window, as packed 0xRRGGBB rows.
public struct Bitmap: Sendable {
    let width: Int
    let height: Int
    let scale: CGFloat
    let pixels: [UInt32]

    init(_ image: CGImage, scale: CGFloat) throws {
        let row = image.width * 4
        guard image.bitsPerPixel == 32, image.bitsPerComponent == 8, image.bytesPerRow >= row,
            image.bitmapInfo.contains(.byteOrder32Little), let data = image.dataProvider?.data as Data?,
            data.count >= (image.height - 1) * image.bytesPerRow + row
        else { throw RegionError.capture }
        self.init(width: image.width, height: image.height, scale: scale) { target in
            data.withUnsafeBytes { source in
                guard let from = source.baseAddress, let to = UnsafeMutableRawPointer(target.baseAddress) else {
                    return
                }
                for y in 0..<image.height {
                    to.advanced(by: y * row).copyMemory(from: from.advanced(by: y * image.bytesPerRow), byteCount: row)
                }
            }
            for i in target.indices { target[i] &= 0xFFFFFF }
        }
    }

    init(width: Int, height: Int, scale: CGFloat, fill: (UnsafeMutableBufferPointer<UInt32>) -> Void) {
        self.width = width
        self.height = height
        self.scale = scale
        pixels = [UInt32](unsafeUninitializedCapacity: width * height) { buffer, count in
            buffer.initialize(repeating: 0)
            fill(buffer)
            count = width * height
        }
    }

    func columns(_ range: ClosedRange<CGFloat>) -> Range<Int> { Self.indices(range, scale: scale, count: width) }
    func rows(_ range: ClosedRange<CGFloat>) -> Range<Int> { Self.indices(range, scale: scale, count: height) }

    static func indices(_ range: ClosedRange<CGFloat>, scale: CGFloat, count: Int) -> Range<Int> {
        let low = min(count, max(0, Int((range.lowerBound * scale).rounded(.down))))
        return low..<max(low, min(count, Int((range.upperBound * scale).rounded(.up))))
    }

    func rowHashes(_ columns: Range<Int>) -> [UInt64] {
        pixels.withUnsafeBufferPointer { p in
            (0..<height).map { y in p.baseAddress.map { Self.hash($0 + y * width, columns) } ?? 0 }
        }
    }

    /// One row of pixels. The unused fourth byte may differ between images.
    static func hash(_ row: UnsafePointer<UInt32>, _ columns: Range<Int>) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for x in columns { hash = (hash ^ UInt64(row[x] & 0xFFFFFF)) &* 0x100_0000_01b3 }
        return hash
    }

    func hash(columns: Range<Int>, rows: Range<Int>) -> UInt64 {
        pixels.withUnsafeBufferPointer { p in
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for y in rows { for x in columns { hash = (hash ^ UInt64(p[y * width + x])) &* 0x100_0000_01b3 } }
            return hash
        }
    }

    static func near(_ a: UInt32, _ b: UInt32) -> Bool {
        difference(a, b) < 3
    }

    /// Grey tool rows are not part of the message below them, while a link or a name in it is.
    public static func isSimilar(_ a: UInt32, _ b: UInt32) -> Bool { difference(a, b) < 64 }

    static func difference(_ a: UInt32, _ b: UInt32) -> Int {
        max(
            abs(Int(a & 255) - Int(b & 255)), abs(Int(a >> 8 & 255) - Int(b >> 8 & 255)),
            abs(Int(a >> 16 & 255) - Int(b >> 16 & 255)))
    }

    /// The longest run that differs from the row above. Text never forms long runs.
    func border(on y: Int, in columns: Range<Int>) -> Range<Int> {
        pixels.withUnsafeBufferPointer { p in
            var best = 0..<0
            var start = columns.lowerBound
            for x in columns {
                let (a, b) = (p[y * width + x], p[(y - 1) * width + x])
                if a == b || Self.near(a, b) { start = x + 1 }
                if x + 1 - start > best.count { best = start..<(x + 1) }
            }
            return best
        }
    }

    func colors(columns: Range<Int>, rows: Range<Int>) -> (background: UInt32, ink: UInt32) {
        var counts: [UInt32: Int] = [:]
        pixels.withUnsafeBufferPointer { p in
            for y in rows { for x in columns { counts[p[y * width + x], default: 0] += 1 } }
        }
        let background = counts.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? 0xFFFFFF
        let ink = counts.keys.max { Self.difference($0, background) < Self.difference($1, background) } ?? 0
        return (background, ink)
    }

    /// Horizontal extents of ink in points. Gaps up to `gap` do not split a run.
    func runs(
        in x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>, background: UInt32, joining gap: CGFloat = 2.5
    ) -> [ClosedRange<CGFloat>] {
        let rows = rows(y)
        var output: [ClosedRange<CGFloat>] = []
        for column in columns(x) where !isFlat(columns: column..<(column + 1), rows: rows, color: background) {
            let low = CGFloat(column) / scale
            let high = CGFloat(column + 1) / scale
            if let last = output.last, low - last.upperBound <= gap {
                output[output.count - 1] = last.lowerBound...high
            } else {
                output.append(low...high)
            }
        }
        return output
    }

    func inkHeight(of run: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>, background: UInt32) -> CGFloat {
        let columns = columns(run)
        return CGFloat(rows(y).filter { !isFlat(columns: columns, rows: $0..<($0 + 1), color: background) }.count)
            / scale
    }

    /// Amount of ink in small tiles, relative to the contrast of the text. It stays the same when
    /// hovering changes only the colour of the text or of the area behind it.
    func shape(of rect: CGRect, colors: (background: UInt32, ink: UInt32)) -> [UInt8] {
        let background = colors.background
        let contrast = max(1, Self.difference(background, colors.ink))
        let tile: CGFloat = 8
        var output: [UInt8] = []
        for y in stride(from: rect.minY, to: rect.maxY, by: tile) {
            for x in stride(from: rect.minX, to: rect.maxX, by: tile) {
                let rows = rows(y...min(rect.maxY, y + tile))
                let columns = columns(x...min(rect.maxX, x + tile))
                let sum = pixels.withUnsafeBufferPointer { p in
                    rows.reduce(0) { total, y in
                        columns.reduce(total) { $0 + Self.difference(p[y * width + $1], background) }
                    }
                }
                output.append(UInt8(min(255, sum * 255 / (contrast * max(1, rows.count * columns.count)))))
            }
        }
        return output
    }

    /// The pixels of a recognised line. Its box is only approximate, so follow the ink up and down to the
    /// first blank row.
    func line(_ box: CGRect, text: String = "", in x: ClosedRange<CGFloat>, top: CGFloat, background: UInt32)
        -> ChatLine
    {
        let columns = columns(x)
        let core = rows((box.midY - 0.3 * box.height)...(box.midY + 0.3 * box.height))
        let limit = rows(max(0, box.minY - 5)...(box.maxY + 5))
        func isBlank(_ row: Int) -> Bool { isFlat(columns: columns, rows: row..<(row + 1), color: background) }
        var (low, high) = (core.lowerBound, core.upperBound)
        while low > limit.lowerBound, !isBlank(low - 1) { low -= 1 }
        while high < limit.upperBound, !isBlank(high) { high += 1 }
        func isEmpty(_ column: Int) -> Bool {
            isFlat(columns: column..<(column + 1), rows: low..<high, color: background)
        }
        let start = columns.first { !isEmpty($0) } ?? columns.lowerBound
        let end = (columns.last { !isEmpty($0) } ?? start) + 1
        let output = (low..<high).flatMap { pixels[($0 * width + start)..<($0 * width + end)] }
        return ChatLine(
            text: text,
            frame: CGRect(
                x: CGFloat(start) / scale, y: CGFloat(low) / scale - top, width: CGFloat(end - start) / scale,
                height: CGFloat(high - low) / scale),
            width: end - start, pixels: output)
    }

    func isFlat(columns: Range<Int>, rows: Range<Int>, color: UInt32) -> Bool {
        pixels.withUnsafeBufferPointer { p in
            rows.allSatisfy { y in
                columns.allSatisfy { x in
                    let value = p[y * width + x]
                    return value == color || Self.near(value, color)
                }
            }
        }
    }
}

/// One line of a paragraph exactly as the client drew it.
public struct ChatLine: Equatable, Sendable {
    public let text: String
    /// Area of the ink in window points. `y` counts from the top of the paragraph.
    public let frame: CGRect
    let width: Int
    let pixels: [UInt32]

    public init(text: String, frame: CGRect, width: Int, pixels: [UInt32]) {
        self.text = text
        self.frame = frame
        self.width = width
        self.pixels = pixels
    }

    private var scale: CGFloat { CGFloat(width) / frame.width }

    /// The part left of `x`, such as a list bullet.
    public func prefix(to x: CGFloat) -> ChatLine? {
        let count = Int(((x - frame.minX) * scale).rounded())
        guard count > 0, count < width else { return nil }
        let rows = stride(from: 0, to: pixels.count, by: width)
        return ChatLine(
            text: "", frame: CGRect(x: frame.minX, y: frame.minY, width: CGFloat(count) / scale, height: frame.height),
            width: count, pixels: rows.flatMap { pixels[$0..<($0 + count)] })
    }

    /// Area in square points that the strokes between two positions cover. Bold text covers more.
    public func ink(in x: ClosedRange<CGFloat>, background: UInt32, ink: UInt32) -> CGFloat {
        let low = max(0, min(width, Int(((x.lowerBound - frame.minX) * scale).rounded())))
        let high = max(low, min(width, Int(((x.upperBound - frame.minX) * scale).rounded())))
        var sum = 0
        for row in stride(from: 0, to: pixels.count, by: max(1, width)) {
            for value in pixels[(row + low)..<(row + high)] { sum += Bitmap.difference(value, background) }
        }
        return CGFloat(sum) / CGFloat(max(1, Bitmap.difference(ink, background))) / (scale * scale)
    }

    /// Height of the ink right of `x`. Pixels at the edge of a stroke count from half its colour.
    public func inkHeight(from x: CGFloat, background: UInt32, ink: UInt32) -> CGFloat {
        let low = max(0, min(width, Int(((x - frame.minX) * scale).rounded())))
        let half = Bitmap.difference(ink, background) / 2
        let rows = stride(from: 0, to: pixels.count, by: max(1, width)).filter { row in
            pixels[(row + low)..<(row + width)].contains { Bitmap.difference($0, background) >= half }
        }
        guard let top = rows.first, let bottom = rows.last else { return 0 }
        return CGFloat((bottom - top) / width + 1) / scale
    }

    public func image() -> CGImage? {
        guard width > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
            let data = CGDataProvider(data: pixels.withUnsafeBytes { Data($0) } as CFData)
        else { return nil }
        return CGImage(
            width: width, height: pixels.count / width, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little),
            provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// One paragraph in window points with a top-left origin.
public struct ChatBlock: Equatable, Sendable {
    public internal(set) var text: String
    public let marker: String
    /// Where the text after a list marker begins.
    public let content: CGFloat
    public private(set) var rect: CGRect
    /// The original text. It is moved when a translation needs space, but never drawn again or resized.
    public let lines: [ChatLine]
    /// The paragraph plus the empty background around it. Drawing here hides nothing else.
    public private(set) var room: CGRect
    /// Right end of the empty background beyond the conversation column.
    public private(set) var reach: CGFloat
    /// Font size, if it is not the size of ordinary text on this page.
    public internal(set) var size: CGFloat?
    public let background: UInt32
    public let ink: UInt32
    /// The empty rest of a row that has an icon or a disclosure arrow. Such a row stays as it is.
    public let aside: ClosedRange<CGFloat>?
    /// The disclosure arrow of such a row.
    public internal(set) var arrow: ChatLine?
    /// Has other text beside it, as in a table. It must stay in its row and column.
    public internal(set) var isCell = false
    /// Bottom of the empty page below, if nothing follows for a while. The next message will need that space.
    public internal(set) var spare: CGFloat?
    /// The bubble around the paragraph and the left end of the empty page beside it.
    public internal(set) var bubble: Bubble?
    /// Right end of the last line, which moves when a reply continues.
    let tail: CGFloat

    public struct Bubble: Equatable, Sendable {
        public var rect: CGRect
        public let start: CGFloat
        /// Height of the empty page below, in which the bubble may grow.
        public let below: CGFloat
        /// Whether the bubble begins above this paragraph and ends below it, without other text between.
        public let isTop: Bool
        public let isBottom: Bool
    }

    public func moved(by dy: CGFloat) -> Self {
        var next = self
        next.rect.origin.y += dy
        next.room.origin.y += dy
        next.bubble?.rect.origin.y += dy
        next.spare = spare.map { $0 + dy }
        return next
    }

    /// Something may have been beside the text while a reply was still appearing.
    func widened(to other: Self, bottom: CGFloat) -> Self {
        var next = self
        // Smaller differences are only inaccuracies, and must not cause another layout.
        if other.room.maxX > room.maxX + 4 { next.room.size.width = other.room.maxX - room.minX }
        if other.reach > reach + 4 { next.reach = other.reach }
        // Scrolled towards the edge, less of the empty page is in sight. It is as large as before.
        let isCut = other.spare.map { $0 < spare ?? 0 && $0 > bottom - 16 } ?? false
        if !isCut, abs((other.spare ?? 0) - (spare ?? 0)) > 4 { next.spare = other.spare }
        return next
    }

    /// Recognised borders vary by a few points. A new row is far higher than that.
    func isInPlace(of other: Self) -> Bool {
        abs(rect.minX - other.rect.minX) < 8 && abs(rect.minY - other.rect.minY) < 8
            && abs(rect.maxY - other.rect.maxY) < 8 && abs(tail - other.tail) < 3
    }
}

public struct ChatPage: Sendable {
    /// A paragraph with its pixels at the last reading. It may have scrolled out of the viewport since.
    private struct Entry: Sendable {
        var block: ChatBlock
        var area: CGRect
        /// Includes the blank space after the text, where a growing reply continues on the same row.
        let end: CGFloat
        let print: UInt64
        let shape: Shape

        struct Shape {
            let background: UInt32
            let text: [UInt8]
            /// Right behind the last character, where a reply continues. An arrow keeps more distance.
            let after: [UInt8]

            init(_ area: CGRect, bitmap: Bitmap) {
                let colors = bitmap.colors(
                    columns: bitmap.columns(area.minX...area.maxX), rows: bitmap.rows(area.minY...area.maxY))
                background = colors.background
                text = bitmap.shape(of: area, colors: colors)
                after = bitmap.shape(
                    of: CGRect(x: area.maxX + 1, y: area.minY, width: 4, height: area.height), colors: colors)
            }
        }

        init(_ block: ChatBlock, bitmap: Bitmap) {
            self.block = block
            area = block.rect
            end = max(block.rect.maxX, block.room.maxX)
            print = Self.print(area, end: end, bitmap: bitmap)
            shape = Shape(area, bitmap: bitmap)
        }

        static func print(_ area: CGRect, end: CGFloat, bitmap: Bitmap) -> UInt64 {
            bitmap.hash(columns: bitmap.columns(area.minX...end), rows: bitmap.rows(area.minY...area.maxY))
        }

        func isExact(_ bitmap: Bitmap, dy: CGFloat) -> Bool {
            Self.print(area.offsetBy(dx: 0, dy: dy), end: end, bitmap: bitmap) == print
        }

        /// The same text with other colours, an underline or an arrow that appeared beside it.
        func isRestyled(_ bitmap: Bitmap, dy: CGFloat) -> Bool {
            let now = Shape(area.offsetBy(dx: 0, dy: dy), bitmap: bitmap)
            // Hovering changes the background a little. Another theme needs another reading.
            guard now.text.count == shape.text.count, now.after.count == shape.after.count,
                Bitmap.isSimilar(now.background, shape.background)
            else { return false }
            func changes(_ a: [UInt8], _ b: [UInt8]) -> Int {
                zip(a, b).filter { abs(Int($0) - Int($1)) > 24 }.count
            }
            return changes(shape.after, now.after) == 0
                && changes(shape.text, now.text) <= max(1, shape.text.count / 10)
        }

        /// Whether the space below is still empty. Buttons that appear there on hovering do not count.
        func hasSpare(_ bitmap: Bitmap, dy: CGFloat, bottom: CGFloat) -> Bool {
            guard let spare = block.spare else { return true }
            let (top, end) = (block.room.maxY + dy, min(spare + dy, bottom - 2))
            guard end > top + 1 else { return true }
            let columns = bitmap.columns(area.minX...max(area.maxX, block.room.maxX))
            let rows = bitmap.rows(top...end)
            let used = rows.lazy.filter {
                !bitmap.isFlat(columns: columns, rows: $0..<($0 + 1), color: shape.background)
            }.prefix(Int(34 * bitmap.scale) + 1).count
            return CGFloat(used) <= 34 * bitmap.scale
        }

        func moved(by dy: CGFloat) -> Entry {
            var next = self
            next.block = block.moved(by: dy)
            next.area.origin.y += dy
            return next
        }
    }

    private let entries: [Entry]
    /// Paragraphs from top to bottom. The first and last ones may be outside the viewport.
    public var blocks: [ChatBlock] { entries.map(\.block) }
    let column: ClosedRange<CGFloat>
    public let viewport: ClosedRange<CGFloat>
    /// Font size of ordinary text.
    public let textSize: CGFloat
    private let hashes: [UInt64]
    private let size: [Int]
    let scale: CGFloat

    public struct Match: Sendable {
        /// How far each paragraph moved, or nil if its content changed.
        public private(set) var offsets: [CGFloat?]
        public let isUnchanged: Bool
        /// The page scrolled or several paragraphs changed. A timer or a growing reply changes only one.
        public let isDisturbed: Bool
        public let fingerprint: [UInt64]
        /// How far the page as a whole moved.
        public let shift: CGFloat
        /// All rows of the image.
        let hashes: [UInt64]
        fileprivate let isExact: [Bool]
        /// Out of sight, so that the offset is only that of the page.
        fileprivate var isHidden: [Bool]

        /// While a page moves, checks what came into sight since then. A row above it may have opened or closed.
        public func checked(by later: Match) -> Match? {
            var next = self
            for i in offsets.indices where isHidden[i] && !later.isHidden[i] {
                next.isHidden[i] = false
                if later.offsets[i] == nil { next.offsets[i] = nil }
            }
            return next.isHidden == isHidden ? nil : next
        }
    }

    private static let header: CGFloat = 48

    /// `editor` is the focused input, if the system reports it. Unsent drafts must never become blocks.
    init?(_ raw: [OCRLine], bitmap: Bitmap, editor: CGRect? = nil) {
        let height = CGFloat(bitmap.height) / bitmap.scale
        let rows = Self.joinRows(raw).map(Self.withPlainNumber)
        let lines = rows.filter { $0.box.minY >= Self.header }
        // Without a composer it is unknown what is a draft, so nothing is read.
        guard let column = Self.column(lines), let composer = Self.composer(bitmap, column: column, height: height)
        else { return nil }
        self.column = column
        let limit = editor.map {
            $0.maxX > column.lowerBound && $0.minX < column.upperBound ? min($0.minY, composer.top) : composer.top
        }
        let viewport = Self.header...max(Self.header, limit ?? composer.top)
        self.viewport = viewport
        hashes = bitmap.rowHashes(bitmap.columns(column))
        size = [bitmap.width, bitmap.height]
        scale = bitmap.scale
        // The input has the width of the conversation, even while all visible lines are short.
        let right = max(column.upperBound, composer.right - 16)
        func isVisible(_ line: OCRLine) -> Bool {
            line.box.minX >= column.lowerBound - 1 && line.box.maxX <= right + 8
                && line.box.maxY <= viewport.upperBound
        }
        let textSize = Self.textSize(lines.filter(isVisible))
        self.textSize = textSize
        // The header may hide the first lines of a paragraph. What is left of it makes no sense alone.
        let visible = rows.filter(isVisible)
        let cells = visible.filter { line in visible.contains { Self.isBeside($0, line) } }.map(\.box)
        let paragraphs = Self.paragraphs(visible, cells: cells, right: right, width: right - column.lowerBound)
        var blocks = paragraphs.filter { $0[0].box.minY >= Self.header }.compactMap {
            Self.block(
                $0, isCell: cells.contains($0[0].box), bitmap: bitmap, left: column.lowerBound, right: right,
                bottom: viewport.upperBound)
        }
        let areas = Dictionary(blocks.map { ($0.background, $0.rect.width * $0.rect.height) }, uniquingKeysWith: +)
        let background = areas.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
        for i in blocks.indices {
            if let size = blocks[i].size, size > 0.85 * textSize, size < 1.17 * textSize { blocks[i].size = nil }
            if let background, blocks[i].background != background {
                blocks[i].bubble = Self.bubble(
                    blocks[i], page: background, bitmap: bitmap, left: column.lowerBound, right: right)
            }
        }
        // A paragraph at the edge may continue out of sight. It is read once it is complete.
        entries = blocks.filter { Self.isComplete($0.rect, in: viewport) }.map { Entry($0, bitmap: bitmap) }
    }

    private init(_ page: ChatPage, entries: [Entry], textSize: CGFloat) {
        self.entries = entries
        self.textSize = textSize
        column = page.column
        viewport = page.viewport
        hashes = page.hashes
        size = page.size
        scale = page.scale
    }

    private static func isComplete(_ rect: CGRect, in viewport: ClosedRange<CGFloat>) -> Bool {
        rect.minY >= viewport.lowerBound + 8 && rect.maxY <= viewport.upperBound - 8
    }

    /// The conversation in pixels.
    var columns: Range<Int> { Bitmap.indices(column, scale: scale, count: size[0]) }
    var rows: Range<Int> { Bitmap.indices(viewport, scale: scale, count: size[1]) }

    /// Find each paragraph again after scrolling, after something above it opened, or below the pointer.
    /// `moved` is how far the page moved, if that is known. It may be further than one screen.
    public func match(_ bitmap: Bitmap, moved: CGFloat? = nil) -> Match {
        let next = bitmap.rowHashes(bitmap.columns(column))
        guard size == [bitmap.width, bitmap.height] else {
            return Match(
                offsets: entries.map { _ in nil }, isUnchanged: false, isDisturbed: true, fingerprint: next,
                shift: 0, hashes: next, isExact: entries.map { _ in false }, isHidden: entries.map { _ in false })
        }
        let rows = bitmap.rows(viewport)
        let fingerprint = Array(next[rows])
        if (moved ?? 0) == 0, next[rows] == hashes[rows] {
            return Match(
                offsets: entries.map { _ in 0 }, isUnchanged: true, isDisturbed: false, fingerprint: fingerprint,
                shift: 0, hashes: next, isExact: entries.map { _ in true },
                isHidden: entries.map { !Self.isInside($0.area, viewport) })
        }
        let shift =
            moved ?? CGFloat(Self.displacement(from: hashes, to: next, in: rows)?.shift ?? 0) / bitmap.scale
        let candidates = shift == 0 ? [0] : [shift, 0]
        var isExact: [Bool] = []
        var isHidden: [Bool] = []
        var offsets = entries.map { entry -> CGFloat? in
            let inside = candidates.filter { Self.isInside(entry.area.offsetBy(dx: 0, dy: $0), viewport) }
            let exact = inside.first { entry.isExact(bitmap, dy: $0) }
            let found = (exact ?? inside.first { entry.isRestyled(bitmap, dy: $0) }).flatMap {
                entry.hasSpare(bitmap, dy: $0, bottom: viewport.upperBound) ? $0 : nil
            }
            isExact.append(exact != nil)
            isHidden.append(found == nil && !inside.contains(shift))
            return found
        }
        let changed = zip(offsets, isHidden).filter { $0 == nil && !$1 }.count
        // Paragraphs out of sight move with their nearest visible neighbour.
        let known = offsets.indices.filter { offsets[$0] != nil }
        for i in offsets.indices where isHidden[i] {
            offsets[i] = known.min { abs($0 - i) < abs($1 - i) }.map { offsets[$0] } ?? moved
        }
        return Match(
            offsets: offsets, isUnchanged: false, isDisturbed: shift != 0 || changed > 1, fingerprint: fingerprint,
            shift: shift, hashes: next, isExact: isExact, isHidden: isHidden)
    }

    private static func isInside(_ rect: CGRect, _ viewport: ClosedRange<CGFloat>) -> Bool {
        rect.minY >= viewport.lowerBound && rect.maxY <= viewport.upperBound
    }

    /// Keep the first reading of paragraphs that are still there, including those that scrolled away.
    /// Another reading may differ by a character or a point, and the translation would move or repeat.
    public func continuing(_ previous: ChatPage?, _ match: Match?) -> ChatPage {
        guard let previous, let match, match.offsets.contains(where: { $0 != nil }) else { return self }
        var old = previous.entries.indices.compactMap { i in
            match.offsets[i].map { (entry: previous.entries[i].moved(by: $0), isExact: match.isExact[i]) }
        }
        var output = entries.map { entry in
            let found = old.firstIndex {
                entry.block.isInPlace(of: $0.entry.block)
                    && ($0.isExact || Prose.isSame($0.entry.block.text, entry.block.text))
            }
            guard let found else { return entry }
            var next = entry
            next.block = old.remove(at: found).entry.block.widened(to: entry.block, bottom: viewport.upperBound)
            return next
        }
        let distance = 6 * (viewport.upperBound - viewport.lowerBound)
        let hidden = old.map(\.entry).filter {
            !Self.isComplete($0.area, in: viewport) && $0.area.maxY > viewport.lowerBound - distance
                && $0.area.minY < viewport.upperBound + distance
        }
        output.removeAll { entry in hidden.contains { $0.block.rect.intersects(entry.block.rect) } }
        return ChatPage(
            self, entries: (output + hidden).sorted { $0.block.rect.minY < $1.block.rect.minY },
            textSize: abs(previous.textSize - textSize) < 1.5 ? previous.textSize : textSize)
    }

    /// The movement that most rows agree on, or nil if no row is there any more.
    static func displacement(from old: [UInt64], to new: [UInt64], in rows: Range<Int>) -> (shift: Int, votes: Int)? {
        // Blank rows repeat and say nothing about movement, so only unique rows vote.
        var positions: [UInt64: Int?] = [:]
        for y in rows { positions[old[y]] = positions[old[y]] == nil ? .some(y) : .some(nil) }
        var votes: [Int: Int] = [:]
        for y in rows { if case .some(.some(let before)) = positions[new[y]] { votes[y - before, default: 0] += 1 } }
        return votes.max { ($0.value, -abs($0.key)) < ($1.value, -abs($1.key)) }.map { ($0.key, $0.value) }
    }

    // MARK: Layout

    /// Recognition splits a row at inline code or wide spacing. Join the pieces first.
    private static func joinRows(_ lines: [OCRLine]) -> [OCRLine] {
        var output: [OCRLine] = []
        for line in lines.sorted(by: { ($0.box.minX, $0.box.minY) < ($1.box.minX, $1.box.minY) }) {
            let match = output.lastIndex { left in
                let overlap = min(left.box.maxY, line.box.maxY) - max(left.box.minY, line.box.minY)
                let gap = line.box.minX - left.box.maxX
                let height = min(left.box.height, line.box.height)
                return overlap > 0.6 * height && gap > -height && gap < 0.9 * height
            }
            if let match {
                let left = output[match]
                output[match] = OCRLine(
                    text: join(left.text, line.text), confidence: min(left.confidence, line.confidence),
                    box: left.box.union(line.box))
            } else {
                output.append(line)
            }
        }
        return output.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
    }

    /// Side bars and side panes are separated from the conversation by an empty vertical gutter.
    private static func column(_ lines: [OCRLine]) -> ClosedRange<CGFloat>? {
        var bands: [(range: ClosedRange<CGFloat>, area: CGFloat)] = []
        for line in lines.sorted(by: { $0.box.minX < $1.box.minX }) {
            let area = line.box.width * line.box.height
            if let last = bands.last, line.box.minX - last.range.upperBound < 24 {
                bands[bands.count - 1] = (
                    last.range.lowerBound...max(last.range.upperBound, line.box.maxX), last.area + area
                )
            } else {
                bands.append((line.box.minX...line.box.maxX, area))
            }
        }
        return bands.max { $0.area < $1.area }?.range
    }

    /// The box for the next message at the bottom of a conversation. Everything from its top down is ignored.
    /// Its upper and lower borders have the same ends, however tall a draft makes it. Nil on a page without
    /// a conversation, where the draft may be anywhere.
    private static func composer(_ bitmap: Bitmap, column: ClosedRange<CGFloat>, height: CGFloat)
        -> (top: CGFloat, right: CGFloat)?
    {
        let scale = bitmap.scale
        let minimum = Int(max(200, 0.6 * (column.upperBound - column.lowerBound)) * scale)
        let borders = bitmap.rows(header...height).dropFirst().compactMap { y -> (y: Int, ends: Range<Int>)? in
            let ends = bitmap.border(on: y, in: 0..<bitmap.width)
            let left = CGFloat(ends.lowerBound) / scale
            // The straight part of a border begins after its round corner, which may be right of the text.
            guard ends.count >= minimum, left > column.lowerBound - 60, left < column.lowerBound + 30 else {
                return nil
            }
            return (y, ends)
        }
        let boxes = borders.enumerated().compactMap { i, low -> (y: Int, ends: Range<Int>)? in
            guard CGFloat(low.y) / scale > height - 160 else { return nil }
            return borders[..<i].last { top in
                CGFloat(low.y - top.y) >= 30 * scale
                    && CGFloat(abs(low.ends.lowerBound - top.ends.lowerBound)) <= 6 * scale
                    && CGFloat(abs(low.ends.upperBound - top.ends.upperBound)) <= 6 * scale
            }
        }
        // A card or a bubble may be right above.
        return boxes.last.map { (CGFloat($0.y) / scale, CGFloat($0.ends.upperBound) / scale) }
    }

    private static let bullet = try! NSRegularExpression(pattern: #"^\s*(?:[•·●○◦▪．*–-]\s*|\d{1,2}[.、)）]\s*(?!\d))"#)

    /// The dot after a list number is read as a wide one at some positions. The same paragraph would become
    /// another text, with another translation.
    private static func withPlainNumber(_ line: OCRLine) -> OCRLine {
        OCRLine(
            text: line.text.replacingOccurrences(of: #"^(\s*\d{1,2})．"#, with: "$1.", options: .regularExpression),
            confidence: line.confidence, box: line.box)
    }

    private static func markerLength(_ text: String) -> Int {
        bullet.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.range.length ?? 0
    }

    /// Whether `other` is a text in the same row. A bullet or an icon is not.
    private static func isBeside(_ other: OCRLine, _ line: OCRLine) -> Bool {
        let overlap = min(other.box.maxY, line.box.maxY) - max(other.box.minY, line.box.minY)
        return other.box.width >= 24 && overlap > 0.3 * min(other.box.height, line.box.height)
            && (other.box.minX >= line.box.maxX || other.box.maxX <= line.box.minX)
    }

    private static func paragraphs(_ lines: [OCRLine], cells: [CGRect], right: CGFloat, width: CGFloat) -> [[OCRLine]] {
        var groups: [[OCRLine]] = []
        for line in lines {
            let match = groups.lastIndex { group in
                let first = group[0].box
                let last = group[group.count - 1].box
                let height = max(last.height, line.box.height)
                let gap = line.box.minY - last.maxY
                let indent = line.box.minX - first.minX
                // Text in a cell wraps at the width of the cell. Rows of a table are further apart than lines.
                if cells.contains(first) { return abs(indent) < 10 && gap > -0.5 * height && gap < 0.45 * height }
                return !cells.contains(line.box) && markerLength(line.text) == 0 && gap > -0.5 * height
                    && gap < 0.75 * height
                    && min(last.height, line.box.height) > 0.6 * height
                    && indent > -10 && indent < (markerLength(group[0].text) > 0 ? 44 : 10)
                    // Text wraps only after filling its row. A short row ended its paragraph.
                    && last.maxX > right - 0.16 * width
            }
            if let match { groups[match].append(line) } else { groups.append([line]) }
        }
        return groups
    }

    /// Width of the text at one point, so that a width on screen gives the font size. Letters of the
    /// system font are narrower at large sizes, so measure at the size of ordinary text.
    private static func unitWidth(_ text: String) -> CGFloat {
        guard let font = CTFontCreateUIFontForLanguage(.system, 15, nil) else { return 0 }
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) / 15
    }

    static func fontSize(_ line: OCRLine) -> CGFloat? {
        let unit = unitWidth(line.text)
        return line.box.width >= 90 && unit > 0 && markerLength(line.text) == 0 ? line.box.width / unit : nil
    }

    private static func textSize(_ lines: [OCRLine]) -> CGFloat {
        let sizes = lines.filter { $0.box.width >= 150 }.compactMap { line in
            fontSize(line).map { (size: $0, width: line.box.width) }
        }.sorted { $0.size < $1.size }
        // Recognised boxes are a few points wider than their text, so prefer the lower values.
        var rest = 0.35 * sizes.map(\.width).reduce(0, +)
        let middle = sizes.first {
            rest -= $0.width
            return rest <= 0
        }
        return min(20, max(12, ((middle?.size ?? 15) * 2).rounded() / 2))
    }

    /// Text start after an icon. An icon is about as tall as it is wide, and the gap after it is wider
    /// than any space between characters. Recognition may read it as a letter, or miss it.
    /// `isLetter` means that the text starts with a single letter. If that is taller than capitals are,
    /// it is an icon even with an ordinary space after it.
    private static func textStart(_ box: CGRect, isLetter: Bool = false, bitmap: Bitmap, background: UInt32)
        -> CGFloat?
    {
        let range = max(0, box.minX - (isLetter ? 4 : 34))...max(box.minX, min(box.maxX, box.minX + 48))
        // A focused link has a frame right around its icon and text, so look only between its borders.
        let y =
            isLetter
            ? (box.midY - 0.3 * box.height)...(box.midY + 0.3 * box.height) : max(0, box.minY - 2)...(box.maxY + 2)
        let runs = bitmap.runs(in: range, y: y, background: background, joining: isLetter ? 1 : 2.5)
        return zip(runs, runs.dropFirst()).first { icon, text in
            let width = icon.upperBound - icon.lowerBound
            let height =
                isLetter
                ? bitmap.line(box, in: icon, top: 0, background: background).frame.height
                : bitmap.inkHeight(of: icon, y: y, background: background)
            return icon.lowerBound > range.lowerBound + 1 && icon.lowerBound < box.minX + 6
                && (10...22).contains(width) && height >= (isLetter ? 12.5 : 12)
                && abs(width - height) <= (isLetter ? 0.3 : 0.2) * width
                && text.lowerBound - icon.upperBound >= (isLetter ? 4 : 8)
        }?.1.lowerBound
    }

    /// Start of the text after an icon, such as a sheet of paper, that was read as a bullet but is as tall as text.
    private static func tallStart(_ box: CGRect, bitmap: Bitmap, background: UInt32) -> CGFloat? {
        let y = max(0, box.minY - 2)...(box.maxY + 2)
        let runs = bitmap.runs(
            in: max(0, box.minX - 6)...min(box.maxX, box.minX + 48), y: y, background: background, joining: 2.5)
        guard runs.count > 1, (8...22).contains(runs[0].upperBound - runs[0].lowerBound),
            bitmap.inkHeight(of: runs[0], y: y, background: background) >= 10
        else { return nil }
        return runs[1].lowerBound
    }

    /// A list bullet that recognition left out or read as a full stop.
    private static func bullet(_ box: CGRect, bitmap: Bitmap, background: UInt32) -> CGFloat? {
        let range = max(0, box.minX - 34)...max(box.minX, min(box.maxX, box.minX + 30))
        let y = box.minY...box.maxY
        let runs = bitmap.runs(in: range, y: y, background: background)
        return zip(runs, runs.dropFirst()).first { dot, text in
            dot.lowerBound > range.lowerBound + 1 && dot.lowerBound < box.minX + 6
                && (3...8).contains(dot.upperBound - dot.lowerBound)
                && (3...8).contains(bitmap.inkHeight(of: dot, y: y, background: background))
                && text.lowerBound - dot.upperBound >= 6
        }?.0.lowerBound
    }

    /// The first wide gap in a list item is the one after its bullet or number.
    private static func content(_ rect: CGRect, first: CGRect, bitmap: Bitmap, background: UInt32) -> CGFloat? {
        let runs = bitmap.runs(
            in: max(0, rect.minX - 2)...min(rect.maxX, rect.minX + 60), y: first.minY...first.maxY,
            background: background, joining: 4)
        return runs.count > 1 && runs[0].upperBound - runs[0].lowerBound < 28 ? runs[1].lowerBound : nil
    }

    /// The disclosure arrow after a collapsed row is a control, not punctuation.
    private static func arrow(_ rect: CGRect, bitmap: Bitmap, background: UInt32) -> (
        end: CGFloat, area: ClosedRange<CGFloat>
    )? {
        let y = rect.minY...rect.maxY
        let runs = bitmap.runs(
            in: max(rect.minX, rect.maxX - 40)...(rect.maxX + 40), y: y, background: background)
        for (i, arrow) in runs.enumerated().dropFirst() {
            let end = runs[i - 1].upperBound
            if (3...10).contains(arrow.upperBound - arrow.lowerBound), (6.5...20).contains(arrow.lowerBound - end),
                (6...14).contains(bitmap.inkHeight(of: arrow, y: y, background: background)),
                arrow.lowerBound >= rect.maxX - 20,
                i + 1 == runs.count || runs[i + 1].lowerBound - arrow.upperBound >= 12
            {
                return (end, arrow)
            }
        }
        return nil
    }

    private static func bubble(_ block: ChatBlock, page: UInt32, bitmap: Bitmap, left: CGFloat, right: CGFloat)
        -> ChatBlock.Bubble?
    {
        let rect = block.rect
        func isFlat(_ x: ClosedRange<CGFloat>, _ y: ClosedRange<CGFloat>, _ color: UInt32) -> Bool {
            bitmap.isFlat(columns: bitmap.columns(x), rows: bitmap.rows(y), color: color)
        }
        var (minX, maxX, minY, maxY) = (rect.minX - 2, rect.maxX + 2, rect.minY - 2, rect.maxY + 2)
        while minX > rect.minX - 40, isFlat((minX - 1)...minX, rect.minY...rect.maxY, block.background) { minX -= 1 }
        while maxX < right + 40, isFlat(maxX...(maxX + 1), rect.minY...rect.maxY, block.background) { maxX += 1 }
        while minY > rect.minY - 30, isFlat(rect.minX...rect.maxX, (minY - 1)...minY, block.background) { minY -= 1 }
        while maxY < rect.maxY + 30, isFlat(rect.minX...rect.maxX, maxY...(maxY + 1), block.background) { maxY += 1 }
        guard rect.minX - minX >= 8, rect.minY - minY >= 6, maxY - rect.maxY >= 6 else { return nil }
        // Round ends are widest in the middle, so find the page from there.
        let (x, y) = (rect.midX...(rect.midX + 1), rect.midY...(rect.midY + 1))
        func edge(_ from: CGFloat, _ step: CGFloat, _ isPage: (ClosedRange<CGFloat>) -> Bool) -> CGFloat? {
            stride(from: from, through: from + 12 * step, by: step).lazy.map { $0...($0 + 1) }.first(where: isPage).map
            {
                step < 0
                    ? ($0.upperBound * bitmap.scale).rounded(.up) / bitmap.scale
                    : ($0.lowerBound * bitmap.scale).rounded(.down) / bitmap.scale
            }
        }
        minX = edge(minX, -1) { isFlat($0, y, page) } ?? minX
        maxX = edge(maxX, 1) { isFlat($0, y, page) } ?? maxX
        let top = edge(minY, -1) { isFlat(x, $0, page) }
        let bottom = edge(maxY, 1) { isFlat(x, $0, page) }
        (minY, maxY) = (top ?? minY, bottom ?? maxY)
        let isOpen = minX - 2 > left && isFlat(left...(minX - 2), minY...maxY, page)
        let low = maxY + 2
        var end = low
        while end < low + 60, isFlat((isOpen ? left : minX)...maxX, end...(end + 1), page) { end += 1 }
        // While nothing follows, leave space for the next message.
        let below = end < low + 60 ? max(min(17, end - low), min(34, end - low - 16)) : 17
        return ChatBlock.Bubble(
            rect: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY), start: isOpen ? left : minX,
            below: bottom == nil ? 0 : below, isTop: top != nil, isBottom: bottom != nil)
    }

    private static func block(
        _ lines: [OCRLine], isCell: Bool, bitmap: Bitmap, left: CGFloat, right limit: CGFloat, bottom: CGFloat
    ) -> ChatBlock? {
        var whole = lines.map(\.text).reduce("", join)
        let first = lines[0].box
        var rect = lines.dropFirst().reduce(first) { $0.union($1.box) }
        let far = min(limit + 0.35 * (limit - left), CGFloat(bitmap.width) / bitmap.scale - 12)
        let background = bitmap.colors(
            columns: bitmap.columns(first.minX...first.maxX), rows: bitmap.rows(first.minY...first.maxY)
        ).background
        func strip(_ pattern: String) -> Bool {
            guard let range = whole.range(of: pattern, options: .regularExpression) else { return false }
            whole.removeSubrange(range)
            return true
        }
        // The number of a list item may be as wide as an icon.
        let isNumbered = whole.range(of: #"^\s*[1-9]\d?[.、)）]"#, options: .regularExpression) != nil
        var start = isNumbered ? nil : textStart(first, bitmap: bitmap, background: background)
        let letter = #"^\s*[A-Za-z0](?:\s+|(?=\p{Han}))"#
        if start == nil, whole.range(of: letter, options: .regularExpression) != nil {
            start = textStart(first, isLetter: true, bitmap: bitmap, background: background)
            if start != nil { _ = strip(letter) }
        }
        if start == nil, whole.range(of: #"^\s*[•·●．]"#, options: .regularExpression) != nil {
            start = tallStart(first, bitmap: bitmap, background: background)
        }
        let hasIcon =
            strip(
                start == nil
                    ? #"^\s*[①-⑳◎◯○◉◌☐☑✓✔□]\s*"# : #"^\s*(?:[①-⑳◎◯○◉◌☐☑✓✔□•·●．◦©®⊙]\s*|[cCeGoOQ0]\s+)+"#)
            || start != nil
        // What remains of an icon may be read as punctuation. No sentence starts with it.
        _ = strip(#"^\s*(?:[：:；;，,。、＜<〈〉冫^]+\s*|\.(?:\s+|(?=\p{Han})))+"#)
        let hasArrow = strip(#"\s*[〉>›》＞]\s*$"#)
        if hasIcon {
            let indent = min(rect.width / 2, max(0, start.map { $0 - rect.minX } ?? first.height))
            rect.origin.x += indent
            rect.size.width -= indent
        }
        var aside: ClosedRange<CGFloat>?
        var control: ChatLine?
        if lines.count == 1 {
            let arrow = arrow(rect, bitmap: bitmap, background: background)
            if let arrow {
                rect.size.width = arrow.end - rect.minX
                control = bitmap.line(first, in: arrow.area, top: rect.minY, background: background)
            } else if hasArrow {
                rect.size.width -= min(rect.width / 2, first.height * 0.9)
            }
            if hasIcon || arrow != nil {
                let from = (arrow?.area.upperBound ?? rect.maxX) + 12
                let to = blank(from: from, rect.minY...rect.maxY, limit: far, bitmap: bitmap, color: background)
                if to > from { aside = from...to }
            }
        }
        let cut = markerLength(whole)
        var marker = (whole as NSString).substring(to: cut).trimmingCharacters(in: .whitespaces)
        // A bullet may be read as a wide full stop.
        if marker == "．" { marker = "•" }
        if marker.isEmpty, !hasIcon, let dot = bullet(first, bitmap: bitmap, background: background) {
            marker = "•"
            rect = rect.union(CGRect(x: dot, y: rect.minY, width: 1, height: rect.height))
        }
        let text = Prose.normalized((whole as NSString).substring(from: cut))
        // A cell or a collapsed row is complete, however short it is.
        guard Prose.isTranslatable(text) || (isCell || control != nil) && Prose.isLabel(text) else { return nil }
        let colors = bitmap.colors(
            columns: bitmap.columns(rect.minX...rect.maxX), rows: bitmap.rows(rect.minY...rect.maxY))
        let body = rect.insetBy(dx: -3, dy: -3)
        let rows = bitmap.rows(max(0, body.minY)...body.maxY)
        var right = body.maxX
        while right + 4 <= limit + 8,
            bitmap.isFlat(columns: bitmap.columns(right...(right + 4)), rows: rows, color: colors.background)
        {
            right += 4
        }
        let span = bitmap.columns(body.minX...right)
        func isBlank(_ y: CGFloat) -> Bool {
            bitmap.isFlat(columns: span, rows: bitmap.rows(y...(y + 1)), color: colors.background)
        }
        let end = min(bottom, body.maxY + 60)
        var low = body.maxY
        while low + 1 <= end, isBlank(low) { low += 1 }
        // While nothing follows, use less than the smallest gap in a chat. The next message then
        // appears without pushing this one aside.
        var spare: CGFloat?
        if low + 1 <= end {
            low = max(body.maxY, min(low - 3, body.maxY + 40))
        } else {
            var blank = low
            while blank + 1 <= bottom, isBlank(blank) { blank += 1 }
            spare = blank - 14
            low = min(low, body.maxY + 12)
        }
        var high = body.minY
        while high - 1 >= max(header, body.minY - 19), isBlank(high - 1) { high -= 1 }
        let size = lines.enumerated().filter { ($0.offset > 0 || !hasIcon && !hasArrow) }.map(\.element)
            .max { $0.box.width < $1.box.width }.flatMap(fontSize)
        return ChatBlock(
            text: text, marker: marker,
            content: marker.isEmpty
                ? rect.minX : content(rect, first: first, bitmap: bitmap, background: background) ?? rect.minX,
            rect: rect,
            lines: lines.map {
                bitmap.line(
                    $0.box, text: $0.text, in: body.minX...right, top: rect.minY, background: colors.background)
            },
            room: CGRect(x: body.minX, y: high, width: right - body.minX, height: low - high),
            reach: right + 4 > limit
                ? blank(
                    from: right, high...low, limit: far, bitmap: bitmap,
                    color: colors.background) : right,
            size: size, background: colors.background, ink: colors.ink, aside: aside, arrow: control,
            isCell: isCell, spare: spare,
            bubble: nil,
            tail: inkEnd(lines.count == 1 ? rect : lines[lines.count - 1].box, bitmap: bitmap, background: background))
    }

    /// The border of a recognised line varies by a few points, its last character does not.
    private static func inkEnd(_ box: CGRect, bitmap: Bitmap, background: UInt32) -> CGFloat {
        bitmap.runs(
            in: max(box.minX, box.maxX - 40)...(box.maxX + 5), y: box.minY...box.maxY, background: background
        ).last?.upperBound ?? box.maxX
    }

    /// Right end of the blank space from `x`, with a margin before whatever ends it.
    private static func blank(
        from x: CGFloat, _ y: ClosedRange<CGFloat>, limit: CGFloat, bitmap: Bitmap, color: UInt32
    ) -> CGFloat {
        let rows = bitmap.rows(y)
        var end = x
        while end + 4 <= limit, bitmap.isFlat(columns: bitmap.columns(end...(end + 4)), rows: rows, color: color) {
            end += 4
        }
        return end + 4 > limit ? end : max(x, end - 12)
    }

    private static func join(_ a: String, _ b: String) -> String {
        guard let left = a.last, let right = b.first else { return a + b }
        // A row may end at the hyphen of a name or a compound word.
        let isHyphenated = left == "-" && a.dropLast().last.map { $0.isLetter || $0.isNumber } ?? false
        return isHyphenated || Prose.isWide(left) || Prose.isWide(right) ? a + b : a + " " + b
    }
}

enum Prose {
    private static let command = try! NSRegularExpression(
        pattern:
            #"^\s*(?:[$>#]\s|(?:let|const|var|func|import|export|def|git|cd|ls|rm|swift|cargo|node|npm|npx|pnpm|yarn|python3?|pip3?|brew|sudo|curl|echo|cat|docker|mkdir|chmod)\s)"#
    )
    private static let path = #"(?:~|\.{1,2})?(?:/[\w.+%-]+)+/?|[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)+"#
    private static let symbols = Set("{}[]<>=;|\\_$#@+*/~^&`")
    private static let narrow: [Character: Character] = [
        "？": "?", "！": "!", "，": ",", "。": ".", "：": ":", "；": ";", "（": "(", "）": ")",
    ]

    /// Two readings of the same text. A different number is a different text.
    static func isSame(_ a: String, _ b: String) -> Bool {
        guard a.filter(\.isNumber) == b.filter(\.isNumber) else { return false }
        var counts = Dictionary(a.map { ($0, 1) }, uniquingKeysWith: +)
        let common = b.filter {
            guard let count = counts[$0], count > 0 else { return false }
            counts[$0] = count - 1
            return true
        }.count
        return Double(common) >= 0.9 * Double(max(a.count, b.count))
    }

    static func isHan(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { (0x3400...0x9FFF).contains($0.value) } ?? false
    }

    static func isWide(_ character: Character) -> Bool {
        character.unicodeScalars.first.map {
            (0x3000...0x9FFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value)
        }
            ?? false
    }

    /// Recognition may return full-width punctuation inside English sentences.
    static func normalized(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains(where: isHan) ? trimmed : String(trimmed.map { narrow[$0] ?? $0 })
    }

    /// A path inside a sentence has many symbols, so the sentence is also judged without it.
    static func isTranslatable(_ text: String) -> Bool {
        isSentence(text) || isSentence(text.replacingOccurrences(of: path, with: " ", options: .regularExpression))
    }

    /// A few ordinary words, but not a name, a number or a file.
    static func isLabel(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).filter { $0.filter(\.isLetter).count > 1 }
        let isPlain = text.range(of: #"[_/\\<>{}=]|\w\.\w|[a-z][A-Z]"#, options: .regularExpression) == nil
        if text.contains(where: isHan) { return isPlain && text.filter(isHan).count + words.count >= 2 }
        return isPlain && (words.count > 1 || text.range(of: #"^[A-Z][a-z]{2,}$"#, options: .regularExpression) != nil)
    }

    private static func isSentence(_ text: String) -> Bool {
        let han = text.filter(isHan).count
        let words = text.split(whereSeparator: \.isWhitespace).filter { $0.filter(\.isLetter).count > 1 }.count
        guard han >= 4 || (han == 0 && words >= 3) || (han > 0 && han + words >= 4) else { return false }
        guard han > 0 || command.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil else {
            return false
        }
        return Double(text.filter { symbols.contains($0) }.count) < 0.08 * Double(text.count)
    }
}
