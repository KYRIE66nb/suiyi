import Foundation

public enum TextSafety {
    private static let secret = try! NSRegularExpression(
        pattern: #"""
            (?ix)
              (?<![a-z0-9])(?:sk[-_]|gh[pousr]_|github_pat_|glpat-|xox[baprs]-|AIza|AKIA|ASIA)[a-z0-9_-]{10,}
            | (?<![a-z0-9])[a-f0-9]{32}\.[a-z0-9_-]{10,}
            | (?<![a-z0-9])eyJ[a-z0-9_-]{6,}\.[a-z0-9_-]{6,}\.[a-z0-9_-]{6,}
            | -----BEGIN\s+(?:[\w -]+\s+)?PRIVATE\s+KEY-----
            | (?:https?|ftp|postgres(?:ql)?|mysql|redis)://[^\s/:@]+:[^\s/@]+@
            | bearer\s+[a-z0-9+/_.=-]{6,}|basic\s+[a-z0-9+/]{16,}={0,2}
            | (?:api[-_\s]?key|password|passwd|secret|token|authorization|cookie|密码|密钥|令牌)
                ["']?\s*[:=：]\s*["']?[^\s"',;]+
            """#)

    public static func isSensitive(_ text: String) -> Bool {
        secret.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func containsChinese(_ text: String) -> Bool {
        text.range(of: #"\p{Han}"#, options: .regularExpression) != nil
    }

    public static func isEnglishDraft(_ text: String) -> Bool {
        !text.contains("__SY_") && !isSensitive(text)
            && text.range(of: #"[A-Za-z]"#, options: .regularExpression) != nil
            && !containsChinese(ProtectedText(text).body)
    }

    /// A conservative guard for manual edits. It cannot verify the full meaning of a translation.
    public static func canInsert(_ english: String, source: String) -> Bool {
        let original = ProtectedText(source)
        let masked = ProtectedText(english)
        guard !isSensitive(english), !containsChinese(masked.body),
            english.range(of: #"[A-Za-z]"#, options: .regularExpression) != nil,
            !english.contains("__SY_")
        else { return false }

        var added = masked.tokens
        for token in original.tokens {
            guard let index = added.firstIndex(of: token) else { return false }
            added.remove(at: index)
        }
        // Good English turns "github" into "GitHub" and 微信 into "WeChat". Such names look like identifiers.
        guard added.allSatisfy({ $0.range(of: #"^(?:i|mac)?[A-Z][A-Za-z]*$"#, options: .regularExpression) != nil })
        else { return false }

        func matches(_ pattern: String, in value: String) -> Bool {
            value.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        if original.body.contains("重复请求"), !matches(#"两次|二次|2\s*次|twice"#, in: original.body),
            matches(#"\b(twice|two times|2 times)\b"#, in: masked.body)
        {
            return false
        }
        let approval = #"(?:运行|执行|动手|修改)前.*(?:问我|确认|同意)"#
        let rules = [
            (
                #"不要|不许|不得|不准|禁止|不能|请勿|先别|别改|别动|别做|别运行|避免|\b(?:not|never|cannot)\b|n['’]t\b"#,
                #"\b(not|no|never|without|avoid|refrain|cannot|hold off|wait|leave .+ unchanged)\b|n['’]t\b"#
            ),
            (
                #"只(?:能|允许|可|改|做|修改|解释|问|给|要|读|检查|返回|输出|运行|提供)"#,
                #"\b(only|just|solely|exclusively|alone|nothing else|single)\b"#
            ),
            (approval, #"\b(ask|check with me|confirm|approval|permission|consult)\b"#),
            (approval, #"\b(before|first|prior to|in advance|until|without)\b"#),
        ]
        return rules.allSatisfy { !matches($0.0, in: original.body) || matches($0.1, in: masked.body) }
    }
}

struct ProtectedText {
    // Match code spans before individual identifiers. Exclude surrounding prose punctuation.
    private static let technical = try! NSRegularExpression(
        pattern: #"""
            (?x)
              `{3}[\s\S]*?`{3}|`[^`\n]+`
            | (?:https?://|(?:[A-Za-z]:|~|\.\.?)?[/\\])[\w./\\%+:?&=@\x23~-]+(?<![.,;:])
            | (?<![A-Za-z0-9_.-])(?:[A-Za-z0-9_@.-]+[/\\])+[A-Za-z0-9_@.-]+(?<![.,;:])
            | (?<![A-Za-z0-9_])(?:python3?|node|bash|zsh|ruby)[\x20\t]+[A-Za-z0-9_./-]+\.(?:py|js|mjs|ts|sh|rb)
            | (?<![A-Za-z0-9_])(?:(?:npm|pnpm|yarn)[\x20\t]+(?:run|install|add)|(?:pip3?|brew)[\x20\t]+install)
                [\x20\t]+[A-Za-z0-9_@:/.-]+(?<!\.)
            | (?<![A-Za-z0-9_])(?:git|npm|npx|pnpm|yarn|cargo|swift|pip3?|brew|go|docker|make)
                [\x20\t]+(?:install|run|test|build|start|add|diff|status|checkout|commit|push|pull|fetch|log|reset|restore|switch|clone|clean|fmt|check|update|list|init|show|version|--version)
                (?:[\x20\t]+(?:-+[A-Za-z0-9_=.-]+|[A-Za-z0-9_./-]+\.[A-Za-z0-9]+))*
            | (?<![A-Za-z0-9_.-])[A-Za-z0-9_@.-]*\.[A-Za-z][A-Za-z0-9]{0,11}(?![A-Za-z0-9_])
            | (?<![A-Za-z0-9_])(?:--[a-zA-Z][a-zA-Z0-9_-]*|\$[A-Za-z_][A-Za-z0-9_]*|[A-Za-z0-9]+(?:_[A-Za-z0-9]+)+
                |[A-Za-z0-9]*[a-z][A-Z][A-Za-z0-9]*|[A-Za-z_][A-Za-z0-9_]*\(\))(?![A-Za-z0-9_])
            """#)

    let tokens: [String]
    let body: String
    private let prefix = "__SY_" + UUID().uuidString.prefix(8) + "_"

    init(_ source: String) {
        let spans = Self.technical.matches(in: source, range: NSRange(source.startIndex..., in: source))
        let value = NSMutableString(string: source)
        self.tokens = spans.map { value.substring(with: $0.range) }
        for (i, span) in spans.enumerated().reversed() {
            value.replaceCharacters(in: span.range, with: "\(prefix)\(i)__")
        }
        body = value as String
    }

    /// Restores the markers that are present. The caller checks each paragraph for lost names.
    func restoredPartially(_ output: String) -> String {
        tokens.enumerated().reduce(output) {
            $0.replacingOccurrences(of: "\(prefix)\($1.offset)__", with: $1.element)
        }
    }

    func restored(_ output: String) -> String? {
        var value = output
        for (i, original) in tokens.enumerated() {
            let marker = "\(prefix)\(i)__"
            guard let span = value.range(of: marker) else { return nil }
            value.replaceSubrange(span, with: original)
        }
        return value.contains(prefix) ? nil : value
    }
}
