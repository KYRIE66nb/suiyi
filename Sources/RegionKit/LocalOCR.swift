import CryptoKit
import Vision

public struct RegionResult: Sendable {
    public let text: String
    public let confidence: Float
    public let warning: String?
    public var canFollow: Bool { warning == nil }
}

struct OCRLine {
    let text: String
    let confidence: Float
    let box: CGRect
}

struct RegionAnalysis {
    let result: RegionResult
    private let header: CGRect
    private let firstBody: CGRect

    init(_ lines: [OCRLine], expected: String) throws {
        let sorted = lines.sorted { $0.box.maxY > $1.box.maxY }
        guard let top = sorted.first, let minimum = sorted.map(\.confidence).min() else { throw RegionError.noText }
        let hasLabel = top.text == expected && sorted.count > 1
        let body = sorted.dropFirst(hasLabel ? 1 : 0)
        let text = body.map(\.text).joined(separator: "\n")
        header = top.box
        firstBody = body.first?.box ?? .zero

        let warning: String?
        if minimum < 0.85 {
            warning = "有些文字识别把握较低，请先核对或手动粘贴。"
        } else if !hasLabel || top.box.minX > 0.25 || top.box.maxY < 0.82 {
            warning = "未识别到明确的助手标题，请逐次确认回复内容。"
        } else if !Self.singleColumn(sorted) {
            warning = "范围内可能包含多段消息或其他面板，请核对后删减。"
        } else if !Self.isProse(text) {
            warning = "范围内可能包含代码、敏感信息或其他角色的文字，请先删减。"
        } else {
            warning = nil
        }
        result = RegionResult(text: text, confidence: minimum, warning: warning)
    }

    private static func singleColumn(_ lines: [OCRLine]) -> Bool {
        zip(lines, lines.dropFirst()).allSatisfy { previous, line in
            let gap = previous.box.minY - line.box.maxY
            let height = max(previous.box.height, line.box.height)
            return height > 0 && gap > -0.25 * height && gap < 1.5 * height
                && abs(previous.box.minX - line.box.minX) < 0.055
        }
    }

    private static func isProse(_ text: String) -> Bool {
        // The service layer independently checks every outbound request
        // for secrets. This stricter test only controls automatic OCR.
        guard text.contains(where: { $0.isLetter }), text.contains(" "),
            text.range(of: #"[^A-Za-z0-9\s.,?!'’“”‘”"()—–-]"#, options: .regularExpression) == nil
        else { return false }
        let unsafe = #"""
            (?imx)
            ^\s*(?:user|you|human|assistant|claude|codex|chatgpt|system|reply\ to|message|ask\ anything|send|copy|
            git|sudo|npm|npx|pnpm|yarn|python3?|curl|ls|cd|rm|echo|cargo|swift|touch|mv|cp|brew|node|cat|bash|sh|
            docker|mkdir|chmod|pip3?|zsh|make|let|var|func|class|import|return|const|def|if|for|while)\b
            |\b(?:api[ -]?key|token|password|secret|bearer|sk-)
            |[a-z0-9-]{32,}|\w+\(.*\)
            """#
        guard let pattern = try? NSRegularExpression(pattern: unsafe) else { return false }
        return pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil
    }

    func verifyLayout(against initial: Self) throws {
        let tolerance: CGFloat = 0.015
        guard abs(header.minX - initial.header.minX) < tolerance,
            abs(header.minY - initial.header.minY) < tolerance,
            abs(header.height - initial.header.height) < tolerance,
            abs(header.width - initial.header.width) < tolerance,
            abs(firstBody.minX - initial.firstBody.minX) < tolerance,
            abs(firstBody.maxY - initial.firstBody.maxY) < tolerance
        else {
            throw RegionError.changed
        }
    }
}

struct LocalOCR {
    let analysis: RegionAnalysis
    let digest: SHA256.Digest

    static func pixelDigest(of image: CGImage) throws -> SHA256.Digest {
        let row = (image.width * image.bitsPerPixel + 7) / 8
        guard let pixels = image.dataProvider?.data, image.bytesPerRow >= row,
            CFDataGetLength(pixels) >= (image.height - 1) * image.bytesPerRow + row
        else {
            throw RegionError.capture
        }
        // ScreenCaptureKit may align rows. Invisible padding is not part of
        // the selected image and can vary even when no pixels changed.
        return (pixels as Data).withUnsafeBytes { bytes in
            var hash = SHA256()
            for y in 0..<image.height {
                let start = y * image.bytesPerRow
                hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: bytes[start..<(start + row)]))
            }
            return hash.finalize()
        }
    }

    static func recognize(_ image: CGImage, previous: SHA256.Digest?, expected: String) throws -> Self? {
        let digest = try pixelDigest(of: image)
        guard digest != previous else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? []).compactMap { observation -> OCRLine? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return OCRLine(text: candidate.string, confidence: candidate.confidence, box: observation.boundingBox)
        }
        return try Self(analysis: RegionAnalysis(lines, expected: expected), digest: digest)
    }
}
