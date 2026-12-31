import Foundation
import Security

public enum TranslationError: LocalizedError, Equatable, Sendable {
    case invalidAddress, invalidModel, invalidKey, keychain, sensitive, empty, invalidReply
    case truncated, notChinese, rateLimited, network
    case http(Int)
    case bigModelAuth(BigModelAuthError)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress: return "地址需使用 HTTPS，本机回环地址可使用 HTTP。请移除账号、查询参数和片段。"
        case .invalidModel: return "请填写有效的 Model ID。"
        case .invalidKey: return "请填写有效的 API Key，仅本机回环服务可以留空。"
        case .keychain: return "无法访问钥匙串。请检查访问权限后重试。"
        case .sensitive: return "检测到疑似密钥或凭据，已停止发送。请先删减敏感内容。"
        case .empty: return "请先输入要翻译的内容。"
        case .invalidReply: return "没有收到有效的译文，请检查模型和接口协议。"
        case .truncated: return "服务未完整返回译文，请缩短文字后重试。"
        case .notChinese: return "测试未返回中文译文，请检查模型或服务地址。"
        case .rateLimited: return "服务已限流，队列已暂停。请稍后手动重试。"
        case .network: return "连接失败，请检查网络与服务地址后重试。"
        case .bigModelAuth(let cause): return "智谱 HTTP 401 · \(cause.rawValue)　\(cause.explanation)"
        case .http(401): return "HTTP 401，服务未通过身份验证。请核对服务地址和认证方式。"
        case .http(let status): return "翻译服务返回 HTTP \(status)，请检查密钥、模型和服务地址。"
        }
    }
}

// Only display documented codes, never server-controlled messages or echoed credentials.
public enum BigModelAuthError: Int, Sendable {
    case rejected = 1000
    case missingHeader = 1001
    case expired = 1003
    case secondFactor = 1005

    var explanation: String {
        switch self {
        case .rejected: return "身份验证未通过，平台未说明具体原因。请对照可用配置的接口地址和密钥类型。"
        case .missingHeader: return "服务未收到认证信息。请检查网络代理是否移除了认证请求头。"
        case .expired: return "认证令牌已过期，请使用有效凭据重试。"
        case .secondFactor: return "账户需要二次认证，请先在智谱平台完成验证。"
        }
    }

    static func parse(_ data: Data) -> BigModelAuthError? {
        guard data.count <= 65_536,
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let error = json["error"] as? [String: Any]
        else { return nil }
        let code: String
        if let value = error["code"] as? String {
            code = value
        } else if let value = error["code"] as? Int {
            code = String(value)
        } else {
            return nil
        }
        guard code.count == 4, let number = Int(code) else { return nil }
        return Self(rawValue: number)
    }
}

public struct ModelProfile: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var baseURL: String
    public var model: String
    public var revision: Int
    // Versions before 1.0.3 only persisted successful connection tests.
    public var testOnly: Bool?
    public var isTestOnly: Bool { testOnly == true }
    public var displayName: String { isTestOnly ? "未验证 · " + name : name }

    public static var codingPlan: ModelProfile {
        ModelProfile(name: "Coding Plan", baseURL: "https://open.bigmodel.cn/api/coding/paas/v4")
    }

    public init(
        id: UUID = UUID(), name: String = "智谱 · GLM-5.3-Flash",
        baseURL: String = "https://open.bigmodel.cn/api/paas/v4",
        model: String = "glm-5.3-flash", revision: Int = 0
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.model = model
        self.revision = revision
    }

    public func endpoint() throws -> URL {
        let address = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.contains("\\"), address.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
            var parts = URLComponents(string: address, encodingInvalidCharacters: false),
            let host = parts.host, !host.isEmpty, parts.percentEncodedHost?.contains("%") == false,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
            parts.port.map({ (1...65535).contains($0) }) ?? true,
            !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
            parts.scheme?.lowercased() == "https" || (parts.scheme?.lowercased() == "http" && Self.isLoopback(host))
        else {
            throw TranslationError.invalidAddress
        }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        if !parts.path.hasSuffix("/chat/completions") { parts.path += "/chat/completions" }
        guard let url = parts.url else { throw TranslationError.invalidAddress }
        return url
    }

    static func isLoopback(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host.lowercased())
    }

    func checkedKey(_ raw: String) throws -> String {
        let url = try endpoint()
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty || Self.isLoopback(url.host ?? ""),
            key.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw TranslationError.invalidKey }
        return key
    }
}

public enum KeyVault {
    // Bind the credential to the profile AND origin, even if the caller edits the URL in place.
    static func account(for profile: ModelProfile) throws -> String {
        let url = try profile.endpoint()
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else {
            throw TranslationError.invalidAddress
        }
        return "\(profile.id.uuidString)@\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    private static func query(for profile: ModelProfile) throws -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "SuiYi.Translation.ChatCompletions",
            kSecAttrAccount as String: try account(for: profile),
            kSecAttrSynchronizable as String: false,
        ]
    }

    public static func read(for profile: ModelProfile) throws -> String? {
        var query = try query(for: profile)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
            let key = String(data: data, encoding: .utf8)
        else { throw TranslationError.keychain }
        return key
    }

    public static func save(_ key: String, for profile: ModelProfile) throws {
        let value = try profile.checkedKey(key)
        if value.isEmpty { return try delete(for: profile) }
        let query = try query(for: profile)
        let attributes = [kSecValueData as String: Data(value.utf8)]
        var item = query.merging(attributes) { _, new in new }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        }
        guard status == errSecSuccess else { throw TranslationError.keychain }
    }

    public static func delete(for profile: ModelProfile) throws {
        let status = SecItemDelete(try query(for: profile) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw TranslationError.keychain }
    }
}
