import AppKit
import RegionKit
import Translation

struct InlineItem: Equatable {
    let block: ChatBlock
    let chinese: String
    let english: String
    var isChinese: Bool { block.text == chinese }
    var translation: String { isChinese ? english : chinese }
}

/// All Chinese of a passage above all of its English. The original keeps its look and size, its lines
/// only move together. Rows with an icon or an arrow keep their place, with the translation beside them.
struct InlineFlow {
    struct Text {
        let string: NSAttributedString
        var frame: CGRect
    }

    /// An original line at its new place.
    struct Line {
        let image: CGImage
        let frame: CGRect
    }

    struct Section {
        let members: [Int]
        let background: NSColor
        /// Areas of the original text to paint over, if it moved.
        var covers: [CGRect] = []
        /// A bubble that became wider or higher.
        var bubble: CGRect?
        /// Another paragraph is above in the same bubble.
        var isBubbleOpen = false
        var lines: [Line] = []
        var texts: [Text] = []
        var glyphs: [Glyphs] = []
        /// Includes the original, also where it did not move.
        var frame: CGRect = .null

        /// Everything that is drawn. Characters may reach a little beyond their frames.
        var area: CGRect {
            (covers + lines.map(\.frame) + texts.map(\.frame)).reduce(frame.union(bubble ?? .null)) { $0.union($1) }
                .insetBy(dx: -8, dy: -8).integral
        }

        /// How much further down this is than another section that looks the same. Nil if it looks different.
        func shift(from other: Section, _ items: [InlineItem], _ others: [InlineItem]) -> CGFloat? {
            // Pages move by whole pixels. Positions add up with small rounding errors.
            let dy = ((frame.minY - other.frame.minY) * 2).rounded() / 2
            func isNear(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }
            func isMoved(_ a: CGRect, _ b: CGRect) -> Bool {
                isNear(a.minX, b.minX) && isNear(a.minY, b.minY + dy) && isNear(a.width, b.width)
                    && isNear(a.height, b.height)
            }
            func isSame<T>(_ a: [T], _ b: [T], _ test: (T, T) -> Bool) -> Bool {
                a.count == b.count && zip(a, b).allSatisfy(test)
            }
            guard background == other.background, isBubbleOpen == other.isBubbleOpen, isMoved(frame, other.frame),
                isSame([bubble].compactMap { $0 }, [other.bubble].compactMap { $0 }, isMoved),
                isSame(covers, other.covers, isMoved), isSame(lines, other.lines, { isMoved($0.frame, $1.frame) }),
                isSame(texts, other.texts, { isMoved($0.frame, $1.frame) && $0.string == $1.string }),
                isSame(
                    glyphs, other.glyphs,
                    { a, b in
                        isNear(a.origin.x, b.origin.x) && isNear(a.origin.y, b.origin.y + dy)
                            && CTLineGetTypographicBounds(a.line, nil, nil, nil)
                                == CTLineGetTypographicBounds(b.line, nil, nil, nil)
                    }),
                isSame(
                    items, others,
                    {
                        $0.translation == $1.translation && $0.block.text == $1.block.text
                            && $0.block.ink == $1.block.ink && $0.block.lines == $1.block.lines
                    })
            else { return nil }
            return dy
        }
    }

    private(set) var sections: [Section] = []
    /// Sizes of a translation. A smaller one is used only if there is no other space.
    static let scales: [CGFloat] = [1, 0.93, 0.86]
    /// How much of the original spacing between lines remains.
    private static let spacings: [CGFloat] = [1, 0.5, 0]
    private static let english: CGFloat = 0.88
    private static let gap: CGFloat = 4

    /// The arrangement of a paragraph and the right end of the space it was chosen for.
    struct Choice: Equatable {
        let step: Int
        let spacing: CGFloat
        let reach: CGFloat
    }

    /// `choices` remembers the arrangement of each paragraph, so that it does not go back and forth.
    init(
        _ items: [InlineItem], textSize: CGFloat, style: InlineStyle = .both, choices: inout [String: Choice]
    ) {
        guard style == .both else {
            sections = Self.whole(items, textSize: textSize, choices: &choices)
            return
        }
        let groups = Self.groups(items, textSize: textSize)
        for (i, group) in groups.enumerated() {
            let first = items[group[0]].block
            let next = i + 1 < groups.count ? items[groups[i + 1][0]].block : nil
            let isTitle = Self.isTitle(first, textSize: textSize)
            if first.aside == nil, !isTitle || first.lines.count > 1 {
                let known = group.compactMap { choices[items[$0].block.text] }
                if let (section, choice) = Self.passage(
                    items, group, below: Self.below(sections, first), next: next, textSize: textSize, known: known)
                {
                    sections.append(section)
                    // The last passage may still grow. It is final once something follows it.
                    if group != groups.last { for i in group { choices[items[i].block.text] = choice } }
                    continue
                }
            }
            sections += group.compactMap { Self.row(items[$0], index: $0, textSize: textSize) }
        }
    }

    /// Bottom of what is already above a paragraph.
    static func below(_ sections: [Section], _ first: ChatBlock) -> CGFloat {
        let above = sections.map(\.frame).filter {
            $0.maxY <= first.rect.maxY && $0.minX < first.room.maxX && first.room.minX < $0.maxX
        }
        return (above.map(\.maxY).max() ?? 0) + gap
    }

    private static func isTitle(_ block: ChatBlock, textSize: CGFloat) -> Bool { (block.size ?? 0) > textSize }

    static func groups(_ items: [InlineItem], textSize: CGFloat, isWhole: Bool = false) -> [[Int]] {
        var output: [[Int]] = []
        func isSeparate(_ block: ChatBlock) -> Bool {
            block.aside != nil || block.isCell || !isWhole && isTitle(block, textSize: textSize)
        }
        for (i, item) in items.enumerated() {
            let next = item.block
            let match = output.lastIndex { group in
                let before = items[group[group.count - 1]]
                let last = before.block
                return !isSeparate(last) && !isSeparate(next) && last.background == next.background
                    && before.isChinese == item.isChinese && (isWhole || Bitmap.isSimilar(last.ink, next.ink))
                    && next.rect.minY - last.rect.maxY < 1.8 * textSize
                    && abs(next.room.maxX - last.room.maxX) < 60
                    && max(last.room.maxY, last.rect.maxY + 4) >= min(next.room.minY, next.rect.minY - 4)
                    && last.rect.maxY <= next.rect.minY + 6 && last.room.minX < next.rect.maxX
                    && next.rect.minX < last.room.maxX
            }
            if let match { output[match].append(i) } else { output.append([i]) }
        }
        return output
    }

    // MARK: Rows

    /// The original stays as it is. Its translation is beside it, in two small lines if one is too long.
    private static func row(_ item: InlineItem, index: Int, textSize: CGFloat) -> Section? {
        let block = item.block
        // Tool and task rows are slightly smaller than messages.
        let size = block.size ?? textSize * 0.95
        let from = block.aside?.lowerBound ?? block.rect.maxX + 14
        let width = max(0, (block.aside?.upperBound ?? block.reach) - from)
        // Chinese characters reach just below the baseline, so their middle is higher above it.
        let hasHan = block.text.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        let middle = block.rect.midY - 1 + (hasHan ? 0.115 * size : 0)
        var section = Section(members: [index], background: NSColor(rgb: block.background))
        func show(_ string: NSAttributedString, height: CGFloat) -> Section {
            let frame = CGRect(
                x: from, y: middle - height / 2, width: min(width, ceil(string.size().width) + 1), height: height)
            section.texts = [Text(string: string, frame: frame)]
            // The line is taller than its characters. The passage below may use that.
            section.frame = frame.insetBy(dx: 0, dy: 1.5)
            return section
        }
        func string(_ scale: CGFloat) -> NSAttributedString {
            text(item.translation, size: size * scale, color: faint(block))
        }
        for scale in [1, 0.9] where string(scale).size().width <= width {
            return show(string(scale), height: ceil(size * scale * 1.3))
        }
        guard width >= 120 else { return nil }
        let two = 2 * lineHeight(size * 0.8)
        if height(string(0.8), width: width) <= two, two <= block.room.height + 2 {
            return show(string(0.8), height: two)
        }
        return show(string(0.9), height: ceil(size * 0.9 * 1.3))
    }

    // MARK: Passages

    private struct Attempt {
        let isJoined: Bool
        let width: Space.Width
    }

    /// Where a passage may be drawn.
    struct Space {
        /// The left side moves by `shift`, if a bubble becomes wider.
        struct Width {
            let shift: CGFloat
            let right: CGFloat
        }

        let left: CGFloat
        let top: CGFloat
        let bottom: CGFloat
        /// Bottom with the empty page below.
        let spare: CGFloat
        let widths: [Width]
        let bubble: CGRect?
        let isBubbleOpen: Bool

        init(_ blocks: [ChatBlock], left: CGFloat, below: CGFloat) {
            self.left = left
            let (first, last) = (blocks[0], blocks[blocks.count - 1])
            let bubbles = blocks.compactMap(\.bubble)
            guard bubbles.count == blocks.count else {
                let right = (blocks.map(\.room.maxX).min() ?? first.room.maxX) - 3
                let reach = max(right, (blocks.map(\.reach).min() ?? right) - 3)
                top = max(first.room.minY, below)
                bottom = last.room.maxY
                spare = max(bottom, last.spare ?? bottom)
                widths = [Width(shift: 0, right: right), Width(shift: 0, right: reach)]
                bubble = nil
                isBubbleOpen = false
                return
            }
            let rect = bubbles.dropFirst().reduce(bubbles[0].rect) { $0.union($1.rect) }
            // A part of a bubble cannot become wider than the rest.
            let isWhole = bubbles[0].isTop && bubbles[bubbles.count - 1].isBottom
            let start = isWhole ? bubbles.map(\.start).max() ?? rect.minX : rect.minX
            top = max(rect.minY + 6, below)
            bottom = rect.maxY - 7 + bubbles[bubbles.count - 1].below
            spare = bottom
            widths = [0, 0.5, 1].map {
                Width(shift: ($0 * (rect.minX - start)).rounded(), right: rect.maxX - (left - rect.minX))
            }
            bubble = rect
            isBubbleOpen = !bubbles[0].isTop
        }
    }

    /// The lines of all paragraphs, and how much closer each may move to the line above it.
    private static func original(_ blocks: [ChatBlock], textSize: CGFloat) -> [(
        line: ChatLine, frame: CGRect, slack: CGFloat
    )] {
        var output: [(line: ChatLine, frame: CGRect, slack: CGFloat)] = []
        for block in blocks {
            let frames = block.lines.map { $0.frame.offsetBy(dx: 0, dy: block.rect.minY) }
            // The same amount for all lines of a paragraph, or they would look uneven.
            let least = zip(frames, frames.dropFirst()).map { $1.minY - $0.maxY }.min() ?? 0
            for (i, line) in block.lines.enumerated() {
                let slack =
                    i > 0
                    ? least - 0.22 * textSize
                    : output.last.map { frames[0].minY - $0.frame.maxY - 0.45 * textSize } ?? 0
                output.append((line, frames[i], max(0, slack.rounded(.down))))
            }
        }
        return output
    }

    /// Nil if there is no space for even one line of translation.
    private static func passage(
        _ items: [InlineItem], _ group: [Int], below: CGFloat, next: ChatBlock?, textSize: CGFloat, known: [Choice]
    ) -> (Section, Choice)? {
        let members = group.map { items[$0] }
        let blocks = members.map(\.block)
        let (first, last) = (blocks[0], blocks[blocks.count - 1])
        let isChinese = members[0].isChinese
        let lines = original(blocks, textSize: textSize)
        guard let start = lines.first?.frame.minY, let end = lines.last?.frame.maxY else { return nil }
        let area = Space(blocks, left: blocks.map(indent).min() ?? first.rect.minX, below: below)
        let left = area.left
        let top = min(start, area.top)
        let attempts =
            [Attempt(isJoined: false, width: area.widths[0])] + area.widths.map { Attempt(isJoined: true, width: $0) }
        func shifts(_ spacing: CGFloat) -> [CGFloat] {
            var sum: CGFloat = 0
            return lines.map {
                sum += ($0.slack * (1 - spacing)).rounded(.down)
                return -sum
            }
        }
        func extent(_ spacing: CGFloat) -> CGFloat { end - start + (shifts(spacing).last ?? 0) }

        // A choice for a narrower space says nothing about this one.
        let reach = area.widths[area.widths.count - 1].right
        let valid = known.filter { $0.reach > reach - 8 }
        let count = scales.count * attempts.count
        var step = min(valid.map(\.step).max() ?? 0, count - 1)
        var string = NSAttributedString()
        var height: CGFloat = 0
        var bottom = area.bottom
        var space: CGFloat { bottom - top - gap }
        func arrange() {
            while true {
                let attempt = attempts[step % attempts.count]
                string = translation(
                    members, isJoined: attempt.isJoined, left: left, scale: scales[step / attempts.count],
                    textSize: textSize)
                height = Self.height(string, width: attempt.width.right - left + attempt.width.shift)
                if extent(0) + height <= space || step + 1 == count { return }
                step += 1
            }
        }
        let firstStep = step
        arrange()
        if step >= attempts.count, step > firstStep, area.spare > bottom {
            // Rather use the empty page than a smaller text.
            (step, bottom) = (firstStep, area.spare)
            arrange()
        }
        let width = attempts[step % attempts.count].width
        if extent(0) + height > space {
            // Last resort. Shorten the translation rather than cover something else.
            let line = lineHeight(size(members[0], scale: scales[step / attempts.count], textSize: textSize))
            height = ((space - extent(0)) / line).rounded(.down) * line
            guard height > 0 else { return nil }
        }
        // Leave as much as possible of the space shared with a passage below.
        let isShared =
            next.map { $0.aside == nil && $0.room.minY < last.room.maxY && $0.room.minX < last.room.maxX } ?? false
        let loosest = isShared ? 0 : valid.map(\.spacing).min() ?? 1
        let spacing = spacings.first { $0 <= loosest && extent($0) + height <= space } ?? 0
        let total = extent(spacing) + gap + height
        let y = max(top, min(start, bottom - total))

        var section = Section(members: group, background: NSColor(rgb: first.background))
        let dx = -width.shift
        // Whole points keep the pixels of the original sharp.
        let dy = isChinese ? (y - start).rounded(.up) : (y + height + gap - start).rounded(.up)
        let text = CGRect(
            x: left + dx, y: isChinese ? start + dy + extent(spacing) + gap : y, width: width.right - left - dx,
            height: height)
        section.texts = [Text(string: string, frame: text)]
        if let bubble = area.bubble {
            let end = max(bubble.maxY, y + total + 7)
            if dx < 0 || end > bubble.maxY {
                section.bubble = CGRect(
                    x: bubble.minX + dx, y: bubble.minY, width: bubble.width - dx, height: end - bubble.minY)
                section.isBubbleOpen = area.isBubbleOpen
            }
        }
        let moved = zip(lines, shifts(spacing)).map { ($0.line, $0.frame.offsetBy(dx: dx, dy: dy + $1), $0.frame) }
        // What did not move needs no copy.
        if section.bubble != nil || moved.contains(where: { $1 != $2 }) {
            section.lines = moved.compactMap { line, frame, _ in line.image().map { Line(image: $0, frame: frame) } }
            section.covers = covers(blocks)
        }
        section.frame = moved.reduce(text.union(section.bubble ?? .null)) { $0.union($1.1) }
        return (section, Choice(step: step, spacing: spacing, reach: reach))
    }

    /// Also covers the space between the paragraphs, where a frame or an underline may appear on hovering.
    static func covers(_ blocks: [ChatBlock]) -> [CGRect] {
        blocks.enumerated().map { i, block in
            let rect = block.rect.insetBy(dx: -3, dy: -4)
            let bottom = i + 1 < blocks.count ? max(rect.maxY, blocks[i + 1].rect.minY - 4) : rect.maxY
            return CGRect(x: rect.minX, y: rect.minY, width: block.room.width, height: bottom - rect.minY)
        }
    }

    /// Where text begins so that its first character is right below the original.
    private static func indent(_ block: ChatBlock) -> CGFloat {
        (block.lines.map(\.frame.minX).min() ?? block.rect.minX) - 1
    }

    private static func size(_ item: InlineItem, scale: CGFloat, textSize: CGFloat) -> CGFloat {
        max(10, (item.block.size ?? textSize) * scale * (item.isChinese ? english : 1))
    }

    private static func translation(
        _ items: [InlineItem], isJoined: Bool, left: CGFloat, scale: CGFloat, textSize: CGFloat
    ) -> NSAttributedString {
        let output = NSMutableAttributedString()
        for (i, item) in items.enumerated() {
            let block = item.block
            // Next to its original, a translation in grey is easier to tell apart.
            let color = item.isChinese ? faint(block) : NSColor(rgb: block.ink)
            if isJoined {
                let space = i == 0 || !item.isChinese && block.marker.isEmpty ? "" : " "
                output.append(
                    text(
                        space + (block.marker.isEmpty ? "" : block.marker + " ") + item.translation,
                        size: size(items[0], scale: scale, textSize: textSize), color: color))
            } else {
                let marker = block.marker.isEmpty ? "" : block.marker + "  "
                output.append(
                    text(
                        marker + item.translation + (i + 1 < items.count ? "\n" : ""),
                        size: size(item, scale: scale, textSize: textSize), color: color,
                        indent: indent(block) - left, marker: marker))
            }
        }
        return output
    }

    // MARK: Drawing

    /// Sections and how far each has moved. What covers an original must not cover a translation near it.
    func draw(_ sections: [(section: Section, dy: CGFloat)]) {
        for draw in [Self.cover, Self.write] {
            for (section, dy) in sections {
                let move = NSAffineTransform()
                move.translateX(by: 0, yBy: dy)
                move.concat()
                draw(section)
                move.invert()
                move.concat()
            }
        }
    }

    static func cover(_ section: Section) {
        section.background.setFill()
        for cover in section.covers { cover.fill() }
        if let bubble = section.bubble {
            NSBezierPath(roundedRect: bubble, xRadius: 12, yRadius: 12).fill()
            if section.isBubbleOpen { CGRect(x: bubble.minX, y: bubble.minY, width: bubble.width, height: 12).fill() }
        }
    }

    static func write(_ section: Section) {
        for line in section.lines {
            NSImage(cgImage: line.image, size: line.frame.size).draw(
                in: line.frame, from: .zero, operation: .copy, fraction: 1, respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.none.rawValue])
        }
        if let context = NSGraphicsContext.current?.cgContext, !section.glyphs.isEmpty {
            context.saveGState()
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            for glyphs in section.glyphs {
                context.textPosition = glyphs.origin
                CTLineDraw(glyphs.line, context)
            }
            context.restoreGState()
        }
        for text in section.texts {
            text.string.draw(
                with: text.frame, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
        }
    }

    private static func faint(_ block: ChatBlock) -> NSColor { NSColor(rgb: block.ink).withAlphaComponent(0.72) }

    private static func height(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(
            text.boundingRect(
                with: CGSize(width: max(20, width), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            ).height)
    }

    private static func lineHeight(_ size: CGFloat) -> CGFloat { (size * 1.24).rounded() }

    private static func text(
        _ value: String, size: CGFloat, color: NSColor, indent: CGFloat = 0, marker: String = ""
    ) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: size)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight(size)
        style.maximumLineHeight = style.minimumLineHeight
        style.firstLineHeadIndent = max(0, indent)
        style.headIndent = style.firstLineHeadIndent
        if !marker.isEmpty { style.headIndent += (marker as NSString).size(withAttributes: [.font: font]).width }
        style.paragraphSpacing = 3
        return NSAttributedString(
            string: value, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }
}

extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(
            srgbRed: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

/// What to show for one captured image of the page.
struct InlinePage: Equatable {
    var items: [InlineItem] = []
    /// How far each paragraph moved since its layout, or nil while its content is changing.
    var offsets: [CGFloat?] = []
    var viewport: ClosedRange<CGFloat> = 0...0
    var textSize: CGFloat = 0
    var style = InlineStyle.both
}

/// Draws the translations above the page. While the page moves, they move as one sheet without being
/// drawn again, on top of the image of the page that belongs to their position.
final class InlineView: NSView {
    /// Changes at once, together with everything else in the same frame.
    private class Still: CALayer {
        override func action(forKey event: String) -> (any CAAction)? { nil }
    }

    /// One step of drawing a section, in window coordinates.
    private final class Part: Still {
        private let area: CGRect
        private let paint: () -> Void

        init(_ area: CGRect, scale: CGFloat, paint: @escaping () -> Void) {
            self.area = area
            self.paint = paint
            super.init()
            anchorPoint = .zero
            bounds.size = area.size
            contentsScale = scale
        }

        override init(layer: Any) {
            let other = layer as? Part
            area = other?.area ?? .zero
            paint = other?.paint ?? {}
            super.init(layer: layer)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { nil }

        override func draw(in context: CGContext) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            context.translateBy(x: -area.minX, y: -area.minY)
            paint()
            NSGraphicsContext.restoreGraphicsState()
        }

        func move(by dy: CGFloat?) {
            isHidden = dy == nil
            if let dy { position = CGPoint(x: area.minX, y: area.minY + dy) }
        }

        /// Only what is near the visible part of the page needs memory for its pixels.
        func prepare(for area: ClosedRange<CGFloat>) {
            let isNear = !isHidden && frame.maxY > area.lowerBound && frame.minY < area.upperBound
            if isNear, contents == nil { setNeedsDisplay() }
            if !isNear, contents != nil { contents = nil }
        }
    }

    private struct Drawing {
        let section: InlineFlow.Section
        let items: [InlineItem]
        /// How far the section moved since it was drawn.
        var shift: CGFloat = 0
        let parts: [Part]
    }

    /// The arrangement of a page. It takes too long for the main thread while the page moves.
    struct Layout: @unchecked Sendable {
        fileprivate let page: InlinePage
        fileprivate let flow: InlineFlow
        fileprivate let choices: [String: InlineFlow.Choice]

        init(_ page: InlinePage, choices: [String: InlineFlow.Choice]) {
            var choices = choices
            flow = InlineFlow(page.items, textSize: page.textSize, style: page.style, choices: &choices)
            self.page = page
            self.choices = choices
        }

        /// Scrolling and hovering change only offsets. The layout, and with it the text size, stays.
        fileprivate func fits(_ other: InlinePage) -> Bool {
            page.items == other.items && page.textSize == other.textSize && page.style == other.style
        }
    }

    private(set) var page = InlinePage()
    private var current = Layout(InlinePage(), choices: [:])
    var flow: InlineFlow { current.flow }
    private var status: String?
    /// The switch in the header. The status is right of it, or below if there is no space.
    private var neighbour: CGRect?
    /// Shows only what is between the header and the input.
    private let stage = Flipped()
    private let world = Still()
    private let mirror = Still()
    private let sheet = Still()
    /// What covers an original must not cover a translation near it, so all covers are below all texts.
    private let covers = Still()
    private let texts = Still()
    private var drawings: [Drawing] = []
    override var isFlipped: Bool { true }

    private final class Flipped: NSView {
        override var isFlipped: Bool { true }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        let root = Still()
        stage.layer = root
        stage.wantsLayer = true
        stage.clipsToBounds = true
        for layer in [world, mirror, sheet, covers, texts] { layer.anchorPoint = .zero }
        mirror.magnificationFilter = .nearest
        mirror.isOpaque = true
        mirror.isHidden = true
        root.addSublayer(world)
        world.sublayers = [mirror, sheet]
        sheet.sublayers = [covers, texts]
        addSubview(stage)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    /// What to arrange before the next update, or nil if it only moves or hides sections.
    func choices(for page: InlinePage) -> [String: InlineFlow.Choice]? {
        guard !current.fits(page) else { return nil }
        return page.style == current.page.style && current.choices.count <= 1000 ? current.choices : [:]
    }

    /// `moved` is how far the page moved since the offsets were measured.
    func update(
        _ page: InlinePage, status: String?, beside neighbour: CGRect? = nil, moved: CGFloat = 0,
        layout ready: Layout? = nil
    ) {
        if page != self.page || status != self.status || neighbour != self.neighbour {
            if let choices = choices(for: page) {
                let next = ready.flatMap { $0.fits(page) ? $0 : nil } ?? Layout(page, choices: choices)
                redraw(next.flow, items: page.items)
                current = next
            }
            self.page = page
            self.status = status
            self.neighbour = neighbour
            for (i, section) in flow.sections.enumerated() {
                let dy = offset(of: section).map { $0 + drawings[i].shift }
                for part in drawings[i].parts { part.move(by: dy) }
            }
            arrange()
            needsDisplay = true
        }
        move(by: moved)
    }

    /// Most sections of a page that moved look the same as before.
    private func redraw(_ flow: InlineFlow, items: [InlineItem], keep: Bool = true) {
        var old = Dictionary(keep ? drawings.map { ($0.items[0].block.text, $0) } : []) { first, _ in first }
        let scale = window?.backingScaleFactor ?? 2
        let next = flow.sections.map { section -> Drawing in
            let members = section.members.map { items[$0] }
            let key = members[0].block.text
            if var drawing = old[key], let shift = section.shift(from: drawing.section, members, drawing.items) {
                old[key] = nil
                drawing.shift = shift
                return drawing
            }
            let area = section.area
            var parts = [Part(area, scale: scale) { InlineFlow.write(section) }]
            if !section.covers.isEmpty || section.bubble != nil {
                parts.append(Part(area, scale: scale) { InlineFlow.cover(section) })
            }
            return Drawing(section: section, items: members, parts: parts)
        }
        drawings = next
        texts.sublayers = next.map { $0.parts[0] }
        covers.sublayers = next.flatMap { $0.parts.dropFirst() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let scale = window?.backingScaleFactor, let last = drawings.first?.parts[0].contentsScale,
            last != scale
        else { return }
        redraw(flow, items: page.items, keep: false)
        for (i, section) in flow.sections.enumerated() {
            for part in drawings[i].parts { part.move(by: offset(of: section)) }
        }
        move(by: sheet.position.y)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        arrange()
    }

    private func arrange() {
        let (top, bottom) = (page.viewport.lowerBound, page.viewport.upperBound)
        stage.frame = CGRect(x: 0, y: top, width: bounds.width, height: bottom - top)
        world.position = CGPoint(x: 0, y: -top)
        mirror.bounds.size = bounds.size
    }

    func move(by dy: CGFloat) {
        sheet.position = CGPoint(x: 0, y: dy)
        let height = page.viewport.upperBound - page.viewport.lowerBound
        let near = (page.viewport.lowerBound - dy - height)...(page.viewport.upperBound - dy + height)
        for drawing in drawings { for part in drawing.parts { part.prepare(for: near) } }
    }

    var moved: CGFloat { sheet.position.y }

    /// An image of the whole window, or nil to see the window itself again.
    func reflect(_ image: Any?) {
        mirror.contents = image
        mirror.isHidden = image == nil
    }
    var isReflecting: Bool { !mirror.isHidden }

    private func offset(of section: InlineFlow.Section) -> CGFloat? {
        guard let dy = section.members.first.flatMap({ page.offsets[$0] }),
            section.members.allSatisfy({ page.offsets[$0] == dy })
        else { return nil }
        return dy
    }

    /// Sections whose paragraphs are all still there and moved together.
    func visibleSections() -> [(section: InlineFlow.Section, dy: CGFloat)] {
        flow.sections.compactMap { section in offset(of: section).map { (section, $0) } }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let status else { return }
        let label = NSAttributedString(
            string: "随译 · " + status,
            attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white])
        let size = label.size()
        var pill = CGRect(x: bounds.midX - size.width / 2 - 10, y: 11, width: size.width + 20, height: 22)
        if let neighbour {
            pill.origin.x = neighbour.maxX + 8
            if pill.maxX > bounds.maxX - 100 { pill.origin = CGPoint(x: neighbour.midX - pill.width / 2, y: 42) }
        }
        NSColor(red: 0.015, green: 0.37, blue: 0.34, alpha: 0.94).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 11, yRadius: 11).fill()
        label.draw(at: CGPoint(x: pill.minX + 10, y: pill.midY - size.height / 2))
    }
}

/// A transparent sheet over the chat window. Clicks, selection and scrolling pass through to the client.
@MainActor
final class InlineOverlay {
    let panel: NSPanel
    let view = InlineView()

    init() {
        panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.level = .normal
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.contentView = view
    }

    func show(
        _ page: InlinePage, status: String?, beside neighbour: CGRect? = nil, moved: CGFloat = 0,
        layout: InlineView.Layout? = nil, over window: PageWindow
    ) {
        guard let primary = NSScreen.screens.first, !page.items.isEmpty || status != nil else { return hide() }
        view.update(page, status: status, beside: neighbour, moved: moved, layout: layout)
        let frame = Placement.appKit(window.frame, primaryHeight: primary.frame.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        // Stay directly above the chat, so windows in front of it still cover the translation.
        panel.order(.above, relativeTo: Int(window.id))
    }

    /// The page and its translations at one position. Both appear in the same frame on the screen.
    func follow(_ image: Any, moved: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.reflect(image)
        view.move(by: moved)
        CATransaction.commit()
    }

    /// The window itself shows the same as its last image now.
    func release() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.reflect(nil)
        CATransaction.commit()
    }

    func hide() {
        if view.isReflecting { release() }
        if panel.isVisible { panel.orderOut(nil) }
    }
}
