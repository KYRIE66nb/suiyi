import Foundation

/// Several paragraphs share one request. Numbered markers keep each translation with its source.
public enum Segments {
    private static let marker = try! NSRegularExpression(pattern: #"\[\[(\d{1,3})\]\]"#)

    public static func join(_ texts: [String]) -> String {
        texts.enumerated().map { "[[\($0.offset + 1)]] \($0.element)" }.joined(separator: "\n")
    }

    /// Returns nil unless every marker appears exactly once and in order. A misplaced translation is worse than none.
    public static func split(_ output: String, count: Int) -> [String]? {
        let value = output as NSString
        let found = marker.matches(in: output, range: NSRange(location: 0, length: value.length))
        guard found.count == count, count > 0,
            found.enumerated().allSatisfy({ value.substring(with: $0.element.range(at: 1)) == String($0.offset + 1) })
        else { return nil }
        let parts = found.enumerated().map { index, match in
            let start = match.range.upperBound
            let end = index + 1 < count ? found[index + 1].range.location : value.length
            return value.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return parts.contains("") ? nil : parts
    }

    /// File names, paths and commands must survive translation unchanged.
    public static func keepsNames(of source: String, in translation: String) -> Bool {
        ProtectedText(source).tokens.allSatisfy(translation.contains)
    }

    private static let units = #"\d\s*(?:小时|分钟|分|秒钟|秒|天)"#

    public static func isChinese(_ text: String) -> Bool {
        let (han, words) = counts(text)
        // "Worked for 2分钟 32秒" is English with the units of the system language.
        if words > 0, counts(text.replacingOccurrences(of: units, with: " ", options: .regularExpression)).han == 0 {
            return false
        }
        return han > 0 && han >= words
    }

    /// A short English answer may keep a Chinese name, so compare it with the source.
    public static func isTranslated(_ source: String, _ answer: String) -> Bool {
        guard isChinese(source) else { return isChinese(answer) }
        let (han, words) = counts(answer)
        return words > 0 && (han < words || han * 2 <= counts(source).han)
    }

    private static func counts(_ text: String) -> (han: Int, words: Int) {
        let body = ProtectedText(text).body.replacingOccurrences(
            of: #"__SY_[0-9A-F]{8}_\d+__"#, with: " ", options: .regularExpression)
        return (
            body.unicodeScalars.filter { (0x3400...0x9FFF).contains($0.value) }.count,
            body.split { !($0.isASCII && $0.isLetter) }.filter { $0.count > 1 }.count
        )
    }
}
