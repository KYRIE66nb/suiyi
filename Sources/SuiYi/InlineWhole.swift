import AppKit
import CoreText
import RegionKit

/// How a chat window shows its messages.
enum InlineStyle: String, Codable, CaseIterable {
    case both, chinese, english

    var title: String {
        switch self {
        case .both: "双语对照"
        case .chinese: "全部中文"
        case .english: "全部英文"
        }
    }

    var short: String {
        switch self {
        case .both: "双语"
        case .chinese: "中文"
        case .english: "英文"
        }
    }

    /// Text that is already in the only language shown stays as it is.
    func translates(isChinese: Bool) -> Bool {
        switch self {
        case .both: true
        case .chinese: !isChinese
        case .english: isChinese
        }
    }
}

/// Which part of a paragraph is bold. Chat answers often start with a bold phrase or sentence.
enum Emphasis: Equatable {
    case none, all
    case lead(End)

    /// Where the bold beginning ends. The translation is bold up to the same place.
    enum End: Equatable {
        case colon, clause
        case sentence(Int)
    }

    private static let sentenceEnds = Set("。！？.!?")
    private static let clauseEnds = Set("，；,;：:")

    /// Positions after each mark that ends a clause or a sentence. A point or comma in a number does not.
    private static func ends(in text: String) -> [(mark: Character, end: String.Index)] {
        text.indices.compactMap { i in
            let next = text.index(after: i)
            guard sentenceEnds.contains(text[i]) || clauseEnds.contains(text[i]) else { return nil }
            if text[i].isASCII, next < text.endIndex, !text[next].isWhitespace { return nil }
            return (text[i], next)
        }
    }

    /// End of the bold beginning of a translation.
    static func boundary(_ end: End, in text: String) -> String.Index? {
        let marks = ends(in: text)
        let sentences = marks.filter { sentenceEnds.contains($0.mark) }
        let match =
            switch end {
            case .colon: marks.first { "：:".contains($0.mark) } ?? marks.first
            case .clause: marks.first
            case .sentence(let count): sentences.indices.contains(count - 1) ? sentences[count - 1] : nil
            }
        return match.flatMap { $0.end < text.endIndex ? $0.end : nil }
    }

    /// Compares the ink of the first line with the same text in the system font. `base` is the usual
    /// ratio on this page, as each client smooths its text differently. Bold text has about 1.4 times that.
    static func of(_ item: InlineItem, size: CGFloat, base: CGFloat) -> Emphasis {
        guard let first = item.block.lines.first else { return .none }
        let text = text(of: item.block)
        let start = item.block.content
        func weight(_ part: String, _ x: ClosedRange<CGFloat>) -> CGFloat {
            ratio(part, x, in: item.block, size: size) ?? 0
        }
        func isBold(_ part: String, _ x: ClosedRange<CGFloat>) -> Bool { weight(part, x) > 1.2 * base }
        guard text.count > 1 else { return .none }
        let isAll = isBold(text, start...max(start, first.frame.maxX))
        var x = start
        var from = text.startIndex
        var bold: [Character] = []
        var previous: CGFloat?
        for (mark, end) in ends(in: text) where end < text.endIndex {
            let part = String(text[from..<end])
            // Too short to measure. It belongs to the next part.
            guard part.trimmingCharacters(in: .whitespaces).count > 2 else { continue }
            let next = x + width(part, size: size, weight: .semibold)
            guard next + 20 < first.frame.maxX else { break }
            let weight = weight(part, x...next)
            guard continuesBold(weight, limit: 1.2 * base, after: previous) else { break }
            previous = weight
            bold.append(mark)
            (x, from) = (next, end)
        }
        let rest = String(text[from...]).trimmingCharacters(in: .whitespaces)
        guard let mark = bold.last, rest.count > 2 else { return isAll ? .all : .none }
        if isAll, isBold(rest, x...max(x, first.frame.maxX)) { return .all }
        if "：:".contains(mark) { return .lead(.colon) }
        return .lead(sentenceEnds.contains(mark) ? .sentence(bold.filter(sentenceEnds.contains).count) : .clause)
    }

    /// Where bold text is only a little heavier, the bold phrase before it is the better measure.
    static func continuesBold(_ weight: CGFloat, limit: CGFloat, after previous: CGFloat?) -> Bool {
        weight > min(limit, 0.9 * (previous ?? .infinity))
    }

    static func base(_ items: [InlineItem], textSize: CGFloat) -> CGFloat {
        let ratios = items.compactMap { item in
            item.block.lines.first.flatMap {
                ratio(
                    text(of: item.block), item.block.content...max(item.block.content, $0.frame.maxX), in: item.block,
                    size: InlineFlow.size(of: item.block, textSize: textSize))
            }
        }.sorted()
        // On a page with few paragraphs, most of them may be bold.
        return ratios.isEmpty ? 0.65 : min(0.72, max(0.5, ratios[(ratios.count - 1) / 2]))
    }

    /// The first line without its list marker.
    static func text(of block: ChatBlock) -> String {
        if block.lines.count == 1 { return block.text }
        let whole = (block.lines.first?.text ?? "").trimmingCharacters(in: .whitespaces)
        guard !block.marker.isEmpty else { return whole }
        if whole.hasPrefix(block.marker) {
            return whole.dropFirst(block.marker.count).trimmingCharacters(in: .whitespaces)
        }
        return String(whole.drop { !$0.isLetter && !$0.isNumber })
    }

    private static func ratio(_ text: String, _ x: ClosedRange<CGFloat>, in block: ChatBlock, size: CGFloat)
        -> CGFloat?
    {
        guard let first = block.lines.first, text.count > 1 else { return nil }
        let regular = area(text, size: size)
        return regular > 0 ? first.ink(in: x, background: block.background, ink: block.ink) / regular : nil
    }

    private static func line(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CTLine {
        CTLineCreateWithAttributedString(
            NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: weight),
                    kCTForegroundColorFromContextAttributeName as NSAttributedString.Key: true,
                ]))
    }

    static func height(_ text: String, size: CGFloat) -> CGFloat {
        CTLineGetBoundsWithOptions(line(text, size: size, weight: .regular), .useGlyphPathBounds).height
    }

    static func width(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(text, size: size, weight: weight), nil, nil, nil))
    }

    /// Blank space that belongs to the first character.
    static func bearing(_ text: String, size: CGFloat) -> CGFloat {
        guard let first = text.first else { return 0 }
        return CTLineGetBoundsWithOptions(line(String(first), size: size, weight: .regular), .useGlyphPathBounds).minX
    }

    /// Area in square points that the strokes of a text cover.
    private static func area(_ text: String, size: CGFloat) -> CGFloat {
        let line = line(text, size: size, weight: .regular)
        let columns = Int(CTLineGetTypographicBounds(line, nil, nil, nil)) + 8
        let rows = Int(size * 1.8)
        var pixels = [UInt8](repeating: 0, count: columns * rows)
        pixels.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return }
            context.setFillColor(gray: 1, alpha: 1)
            context.textPosition = CGPoint(x: 4, y: size * 0.5)
            CTLineDraw(line, context)
        }
        return CGFloat(pixels.reduce(0) { $0 + Int($1) }) / 255
    }
}

// MARK: One language

/// The translation in place of the original, with its size, weight, colour, markers and line spacing.
extension InlineFlow {
    /// One line of a translation. `origin` is the start of its baseline.
    struct Glyphs {
        let line: CTLine
        let origin: CGPoint
    }

    static func size(of block: ChatBlock, textSize: CGFloat) -> CGFloat {
        guard let first = block.lines.first, first.frame.maxX - block.content >= 90 else {
            return block.size ?? textSize
        }
        let text = Emphasis.text(of: block)
        let width = Emphasis.width(text, size: textSize, weight: .regular)
        let size = width > 0 ? textSize * (first.frame.maxX - block.content) / width : textSize
        // Smaller differences come from the spacing of letters and from bold text.
        if abs(size - textSize) < 0.7 { return textSize }
        // Recognition may leave out a symbol, and the rest then seems too wide. Larger text is also taller.
        if size > textSize {
            let height = first.inkHeight(from: block.content, background: block.background, ink: block.ink)
            let middle = (Emphasis.height(text, size: textSize) + Emphasis.height(text, size: size)) / 2
            if height < middle { return textSize }
        }
        return size > 0.7 * textSize && size < 2.2 * textSize ? (size * 2).rounded() / 2 : block.size ?? textSize
    }

    /// Where the text of each paragraph starts, and its size. Measurements vary a little, but paragraphs
    /// that start at the same place look the same.
    static func places(_ items: [InlineItem], textSize: CGFloat) -> [(x: CGFloat, size: CGFloat)] {
        let measured = items.map { item in
            let block = item.block
            let size = size(of: block, textSize: textSize)
            let ink = block.marker.isEmpty ? block.lines.first?.frame.minX ?? block.content : block.content
            return (x: ink - Emphasis.bearing(Emphasis.text(of: block), size: size), size: size)
        }
        func middle(_ values: [CGFloat]) -> CGFloat { values.sorted()[(values.count - 1) / 2] }
        return measured.map { place in
            let column = measured.filter { abs($0.x - place.x) < 3 }
            return (middle(column.map(\.x)), middle(column.map(\.size).filter { abs($0 - place.size) <= 1 }))
        }
    }

    private struct Paragraph {
        let block: ChatBlock
        let x: CGFloat
        let size: CGFloat
        let string: (_ scale: CGFloat) -> NSAttributedString
        /// Baselines of the first and the last original line, and distance between lines relative to the size.
        let baseline: CGFloat
        let end: CGFloat
        let leading: CGFloat

        init(_ item: InlineItem, at place: (x: CGFloat, size: CGFloat), base: CGFloat, leading usual: CGFloat) {
            let block = item.block
            let size = place.size
            let emphasis = Emphasis.of(item, size: size, base: base)
            self.block = block
            self.size = size
            x = place.x
            // A marker right at the text cannot be copied without it.
            let isInline = !block.marker.isEmpty && block.content <= block.rect.minX
            let text = (isInline ? block.marker + " " : "") + item.translation
            string = { scale in
                let output = NSMutableAttributedString(
                    string: text,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: size * scale, weight: emphasis == .all ? .semibold : .regular),
                        kCTForegroundColorAttributeName as NSAttributedString.Key: NSColor(rgb: block.ink).cgColor,
                    ])
                if case .lead(let end) = emphasis, let boundary = Emphasis.boundary(end, in: text) {
                    output.addAttribute(
                        .font, value: NSFont.systemFont(ofSize: size * scale, weight: .semibold),
                        range: NSRange(text.startIndex..<boundary, in: text))
                }
                return output
            }
            let first = block.lines.first?.frame.offsetBy(dx: 0, dy: block.rect.minY) ?? block.rect
            // Chinese characters extend from the top to just below the baseline, Latin letters further down.
            baseline = (first.midY + (item.isChinese ? 0.385 : 0.27) * size).rounded()
            end = baseline + (block.lines.last.map { $0.frame.midY - first.midY + block.rect.minY } ?? 0)
            leading = InlineFlow.leading(block).map { $0 / size } ?? usual
        }
    }

    /// Distance between the lines of a paragraph in points.
    private static func leading(_ block: ChatBlock) -> CGFloat? {
        guard block.lines.count > 1 else { return nil }
        return (block.lines[block.lines.count - 1].frame.midY - block.lines[0].frame.midY)
            / CGFloat(block.lines.count - 1)
    }

    static func whole(_ items: [InlineItem], textSize: CGFloat, choices: inout [String: Choice]) -> [Section] {
        let base = Emphasis.base(items, textSize: textSize)
        let places = places(items, textSize: textSize)
        let known = items.compactMap { leading($0.block) }.sorted()
        let usual = min(1.8, max(1.3, known.isEmpty ? 1.5 : known[known.count / 2] / textSize))
        var output: [Section] = []
        let groups = groups(items, textSize: textSize, isWhole: true)
        for group in groups {
            let first = items[group[0]].block
            if first.aside != nil {
                let row = Paragraph(items[group[0]], at: places[group[0]], base: base, leading: usual)
                if let section = wholeRow(row, index: group[0]) { output.append(section) }
                continue
            }
            let paragraphs = group.map { Paragraph(items[$0], at: places[$0], base: base, leading: usual) }
            let remembered = group.compactMap { choices[items[$0].block.text] }
            guard
                let (section, choice) = replacement(
                    paragraphs, members: group, below: below(output, first), known: remembered)
            else { continue }
            output.append(section)
            if group != groups.last { for i in group { choices[items[i].block.text] = choice } }
        }
        return output
    }

    private static func lines(_ string: NSAttributedString, width: CGFloat) -> [CTLine] {
        let setter = CTTypesetterCreateWithAttributedString(string)
        var output: [CTLine] = []
        var start = 0
        while start < string.length {
            let count = max(1, CTTypesetterSuggestLineBreak(setter, start, Double(max(20, width))))
            output.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)))
            start += count
        }
        return output
    }

    /// Each paragraph starts where its original does. Only one that needs more lines moves the next ones.
    /// Nil if the text does not fit. The original then stays, as a shortened text would hide its content.
    private static func replacement(
        _ paragraphs: [Paragraph], members: [Int], below: CGFloat, known: [Choice]
    ) -> (Section, Choice)? {
        let blocks = paragraphs.map(\.block)
        let space = Space(blocks, left: blocks.map(\.rect.minX).min() ?? 0, below: below)
        // The usual line spacing first, then at most this one. A bubble rather becomes wider than dense.
        let dense: CGFloat = 1.24
        let spacious =
            space.bubble == nil
            ? [(space.widths[0], CGFloat.infinity), (space.widths[0], 1.45)] : space.widths.map { ($0, .infinity) }
        let arrangements = spacious + space.widths.map { ($0, dense) }
        let scales: [CGFloat] = [1, 0.93, 0.86, 0.8]
        let reach = space.widths[space.widths.count - 1].right
        var step = known.filter { $0.reach > reach - 8 }.map(\.step).max() ?? 0
        var bottom = space.bottom
        while step < scales.count * arrangements.count {
            let scale = scales[step / arrangements.count]
            let (width, limit) = arrangements[step % arrangements.count]
            let texts = paragraphs.map { lines($0.string(scale), width: width.right - $0.x + width.shift) }
            func leading(_ i: Int) -> CGFloat {
                (paragraphs[i].size * scale * min(limit, paragraphs[i].leading)).rounded()
            }
            /// Height above the first and below the last baseline.
            func above(_ i: Int) -> CGFloat { 0.9 * paragraphs[i].size * scale }
            func under(_ i: Int) -> CGFloat { 0.25 * paragraphs[i].size * scale }
            func height(_ i: Int) -> CGFloat { CGFloat(texts[i].count - 1) * leading(i) }
            func distance(_ i: Int) -> CGFloat {
                let least = under(i) + above(i + 1) + 0.2 * paragraphs[i].size * scale
                // Paragraphs closer than lines are hard to tell apart, unless the original looks like that.
                let clear = min(1.25 * leading(i), paragraphs[i + 1].baseline - paragraphs[i].end)
                return height(i) + (limit > dense ? max(least, clear) : least)
            }
            var baselines = paragraphs.map(\.baseline)
            for i in baselines.indices.dropFirst() {
                baselines[i] = max(baselines[i], baselines[i - 1] + distance(i - 1))
            }
            let last = baselines.count - 1
            baselines[last] = min(baselines[last], bottom - under(last) - height(last))
            for i in baselines.indices.dropLast().reversed() {
                baselines[i] = min(baselines[i], baselines[i + 1] - distance(i))
            }
            // The first line may use the blank space above, but not more.
            guard baselines[0] >= min(paragraphs[0].baseline, space.top + above(0)) else {
                // Rather use the empty page below than a denser text.
                if bottom < space.spare { bottom = space.spare } else { step += 1 }
                continue
            }
            var section = Section(members: members, background: NSColor(rgb: blocks[0].background))
            section.covers = covers(blocks)
            for (i, paragraph) in paragraphs.enumerated() {
                let baseline = baselines[i].rounded(.down)
                for (k, line) in texts[i].enumerated() {
                    section.glyphs.append(
                        Glyphs(
                            line: line,
                            origin: CGPoint(x: paragraph.x - width.shift, y: baseline + CGFloat(k) * leading(i))))
                }
                if let marker = marker(paragraph, baseline: baseline, shift: width.shift) {
                    section.lines.append(marker)
                }
            }
            let end = baselines[last] + height(last) + under(last)
            section.frame = CGRect(
                x: space.left - width.shift, y: baselines[0] - above(0), width: width.right - space.left + width.shift,
                height: end - baselines[0] + above(0))
            if let bubble = space.bubble, width.shift > 0 || end + 7 > bubble.maxY {
                section.bubble = CGRect(
                    x: bubble.minX - width.shift, y: bubble.minY, width: bubble.width + width.shift,
                    height: max(bubble.maxY, end + 7) - bubble.minY)
                section.isBubbleOpen = space.isBubbleOpen
                section.frame = section.frame.union(section.bubble ?? .null)
            }
            return (section, Choice(step: step, spacing: 1, reach: reach))
        }
        return nil
    }

    /// The bullet or number of the original, moved with its paragraph.
    private static func marker(_ paragraph: Paragraph, baseline: CGFloat, shift: CGFloat) -> Line? {
        let block = paragraph.block
        guard !block.marker.isEmpty, let copy = block.lines.first?.prefix(to: block.content - 2),
            let image = copy.image()
        else { return nil }
        return Line(
            image: image,
            frame: copy.frame.offsetBy(dx: -shift, dy: block.rect.minY + baseline - paragraph.baseline))
    }

    /// A tool or task row. Its icon stays, and its arrow follows the text.
    private static func wholeRow(_ row: Paragraph, index: Int) -> Section? {
        let block = row.block
        guard let aside = block.aside else { return nil }
        for scale in [1, 0.93, 0.86, 0.8] as [CGFloat] {
            let line = CTLineCreateWithAttributedString(row.string(scale))
            let end = row.x + CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            var section = Section(members: [index], background: NSColor(rgb: block.background))
            var cover = block.rect.insetBy(dx: -2, dy: -3)
            var right = end
            if let arrow = block.arrow, let image = arrow.image() {
                let frame = arrow.frame.offsetBy(
                    dx: (end - block.rect.maxX).rounded(), dy: block.rect.minY)
                section.lines = [Line(image: image, frame: frame)]
                cover.size.width = arrow.frame.maxX + 1 - cover.minX
                right = frame.maxX
            }
            guard right <= aside.upperBound else { continue }
            // Where the text is longer, an arrow may appear below it on hovering.
            cover.size.width = max(cover.maxX, right + 1) - cover.minX
            section.covers = [cover]
            section.glyphs = [Glyphs(line: line, origin: CGPoint(x: row.x, y: row.baseline))]
            section.frame = cover
            return section
        }
        return nil
    }
}
