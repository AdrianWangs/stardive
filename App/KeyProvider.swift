import Foundation

enum KeyProvider: String, CaseIterable {
    case openRouter = "OpenRouter"
    case openAI = "OpenAI 官方"
    case gemini = "Google Gemini 官方"
    case soniox = "Soniox"

    static let defaultOpenAIBaseURL = URL(string: "https://api.openai.com/v1")!
    private static let openAIBaseURLKey = "openAIBaseURL"

    static var customOpenAIBaseURLString: String {
        get { UserDefaults.standard.string(forKey: openAIBaseURLKey) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: openAIBaseURLKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: openAIBaseURLKey)
            }
        }
    }

    static func resolvedOpenAIBaseURL(_ raw: String? = nil) -> URL {
        let text = (raw ?? customOpenAIBaseURLString).trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = text.hasSuffix("/") ? String(text.dropLast()) : text
        guard !stripped.isEmpty,
              let url = URL(string: stripped),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else {
            return defaultOpenAIBaseURL
        }
        return url
    }

    var account: SecretStore.Name {
        switch self {
        case .openRouter: .openrouter
        case .openAI: .openai
        case .gemini: .gemini
        case .soniox: .soniox
        }
    }

    var dashboard: URL {
        switch self {
        case .openRouter: URL(string: "https://openrouter.ai/settings/keys")!
        case .openAI: URL(string: "https://platform.openai.com/api-keys")!
        case .gemini: URL(string: "https://aistudio.google.com/apikey")!
        case .soniox: URL(string: "https://console.soniox.com/")!
        }
    }

    static func cleaned(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return value
    }

    func request(key: String, baseURLOverride: String? = nil) -> URLRequest {
        let url: URL
        switch self {
        case .openRouter:
            url = URL(string: "https://openrouter.ai/api/v1/key")!
        case .openAI:
            url = Self.resolvedOpenAIBaseURL(baseURLOverride).appending(path: "models")
        case .gemini:
            url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=5")!
        case .soniox:
            url = URL(string: "https://api.soniox.com/v1/models")!
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        if self == .gemini {
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    enum Check: Equatable {
        case accepted
        case rejected
        case invalidKeyFormat
        case regionBlocked
        case serviceDisabled
        case limited
        case notFound
        case redirected(Int)
        case httpError(Int)
        case badFormat
        case unavailable
        case offline

        var isRejected: Bool {
            switch self {
            case .rejected, .invalidKeyFormat: true
            default: false
            }
        }

        var message: String {
            switch self {
            case .accepted:
                return "连接成功，密钥有效。"
            case .rejected:
                return "访问被拒绝（HTTP 401/403），请检查密钥是否正确及其权限。"
            case .invalidKeyFormat:
                return "密钥无效（HTTP 400）。如使用 Google Gemini，请确认是 AI Studio 生成的 API 密钥（通常以 AIza 开头）。"
            case .regionBlocked:
                return "当前网络/代理地区不受支持（HTTP 400），请切换至美国、日本或新加坡等支持节点后重试。"
            case .serviceDisabled:
                return "该项目的 Generative Language API 尚未启用（HTTP 403），请在 Google AI Studio 重新生成密钥或启用接口。"
            case .limited:
                return "请求过于频繁或额度受限（HTTP 429），请稍后再试。"
            case .notFound:
                return "接口地址不存在（HTTP 404），请检查自定义接口地址（例如末尾是否需要 /v1）。"
            case .redirected(let code):
                return "接口发生了重定向（HTTP \(code)），请填写最终的 HTTPS 地址。"
            case .httpError(let code):
                return "服务器返回异常（HTTP \(code)），请检查网络代理或稍后再试。"
            case .badFormat:
                return "服务器返回了非预期的数据格式（HTTP 200），请检查接口地址或代理拦截。"
            case .unavailable:
                return "无法验证此密钥，请稍后再试。"
            case .offline:
                return "无法连接服务器，请检查网络连接或代理设置。"
            }
        }
    }

    func result(status: Int, data: Data) -> Check {
        let googleInfo = Self.parseGoogleErrorInfo(from: data)
        switch status {
        case 200:
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let valid: Bool
            switch self {
            case .openRouter: valid = json?["data"] is [String: Any]
            case .openAI: valid = (json?["data"] is [[String: Any]]) || (json?["models"] is [[String: Any]])
            case .gemini, .soniox: valid = json?["models"] is [[String: Any]]
            }
            return valid ? .accepted : .badFormat
        case 300..<400:
            return .redirected(status)
        case 400:
            if googleInfo.isRegionBlocked { return .regionBlocked }
            if googleInfo.isInvalidKey { return .invalidKeyFormat }
            return .httpError(400)
        case 401:
            return .rejected
        case 403:
            if googleInfo.isServiceDisabled { return .serviceDisabled }
            if googleInfo.isRegionBlocked { return .regionBlocked }
            return .rejected
        case 404:
            return .notFound
        case 429:
            return .limited
        default:
            return .httpError(status)
        }
    }

    private struct GoogleErrorInfo {
        var isInvalidKey = false
        var isRegionBlocked = false
        var isServiceDisabled = false
    }

    private static func parseGoogleErrorInfo(from data: Data) -> GoogleErrorInfo {
        var info = GoogleErrorInfo()
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any] else { return info }
        let msg = (error["message"] as? String ?? "").lowercased()
        let details = error["details"] as? [[String: Any]] ?? []
        let reasons = details.compactMap { ($0["reason"] as? String)?.uppercased() }

        if reasons.contains("API_KEY_INVALID") || msg.contains("api key not valid") || msg.contains("valid api key") {
            info.isInvalidKey = true
        }
        if msg.contains("location is not supported") || msg.contains("not available in your country") {
            info.isRegionBlocked = true
        }
        if reasons.contains("SERVICE_DISABLED") || reasons.contains("API_KEY_SERVICE_BLOCKED") || msg.contains("has not been used in project") {
            info.isServiceDisabled = true
        }
        return info
    }

    func check(key: String, baseURLOverride: String? = nil) async -> Check {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(for: request(key: key, baseURLOverride: baseURLOverride), delegate: NoRedirects())
            guard let http = response as? HTTPURLResponse else { return .unavailable }
            return result(status: http.statusCode, data: data)
        } catch {
            return .offline
        }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
