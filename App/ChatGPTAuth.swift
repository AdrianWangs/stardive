import ActionModels
import AuthenticationServices
import CryptoKit
import Foundation
import Network
import UIKit

/// A model exposed by `GET https://api.openai.com/v1/models` for the signed-in ChatGPT account.
struct ChatGPTModel: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    /// Optional live supported reasoning effort levels reported by OpenAI `/v1/models`.
    /// `nil` means the endpoint did not provide reasoning metadata; `[]` means explicitly unsupported.
    var supportedReasoningLevels: [String]?
    /// Optional live native default reasoning effort level reported by OpenAI `/v1/models`.
    var defaultReasoningLevel: String?

    init(
        id: String,
        name: String,
        supportedReasoningLevels: [String]? = nil,
        defaultReasoningLevel: String? = nil
    ) {
        self.id = id
        self.name = name
        self.supportedReasoningLevels = supportedReasoningLevels
        self.defaultReasoningLevel = defaultReasoningLevel
    }
}

/// Persisted "Sign in with ChatGPT" OAuth session (stored in Keychain under `SecretStore.Name.chatgpt`).
struct ChatGPTSession: Codable, Equatable, Sendable {
    var clientID: String
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var email: String?
    var hasPlanUsageScope: Bool
}

/// Official "Sign in with ChatGPT" OAuth 2.0 + PKCE + Dynamic Client Registration flow
/// (`https://auth.openai.com/.well-known/openid-configuration`).
///
/// Uses a temporary local `127.0.0.1` loopback redirect listener that immediately responds
/// with a `302` to `stardive://auth/callback?...` so iOS `ASWebAuthenticationSession` catches
/// the callback cleanly and auto-dismisses the authentication sheet.
actor ChatGPTAuth {
    static let shared = ChatGPTAuth()

    static let authorizeURL = URL(string: "https://auth.openai.com/api/accounts/authorize")!
    static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    static let modelsURL = URL(string: "https://api.openai.com/v1/models")!
    static let resourceURI = "https://api.openai.com/v1"
    static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    static let callbackScheme = "stardive"
    static let cachedModelsKey = "chatGPTAvailableModels"

    enum Failure: LocalizedError, Equatable {
        case cancelled
        case notSignedIn
        case planUsageNotGranted
        case loopbackFailed
        case invalidCallback(String)
        case tokenExchangeFailed(String)
        case refreshFailed(String)

        var errorDescription: String? {
            switch self {
            case .cancelled:
                return "已取消 ChatGPT 登录。"
            case .notSignedIn:
                return "尚未登录 ChatGPT 官方账号，请在设置中点击“使用 ChatGPT 账号登录”。"
            case .planUsageNotGranted:
                return "当前 ChatGPT 登录未授予订阅额度共享权限，请退出后重新登录并同意授权。"
            case .loopbackFailed:
                return "无法启动本机 OAuth 回调监听，请重试。"
            case .invalidCallback(let detail):
                return "ChatGPT 登录回调异常：\(detail)"
            case .tokenExchangeFailed(let detail):
                return "ChatGPT 换取访问令牌失败：\(detail)"
            case .refreshFailed(let detail):
                return "ChatGPT 登录令牌已失效，请在设置中重新登录：\(detail)"
            }
        }
    }

    private let session: URLSession

    init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    static func loadSession() -> ChatGPTSession? {
        guard let raw = SecretStore.get(.chatgpt),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ChatGPTSession.self, from: data)
    }

    static var isSignedIn: Bool {
        loadSession() != nil
    }

    static func signOut() {
        SecretStore.remove(.chatgpt)
        UserDefaults.standard.removeObject(forKey: cachedModelsKey)
    }

    static func cachedModels() -> [ChatGPTModel] {
        guard let data = UserDefaults.standard.data(forKey: cachedModelsKey) else { return [] }
        return (try? JSONDecoder().decode([ChatGPTModel].self, from: data)) ?? []
    }

    private static func saveCachedModels(_ models: [ChatGPTModel]) {
        if let data = try? JSONEncoder().encode(models) {
            UserDefaults.standard.set(data, forKey: cachedModelsKey)
        }
    }

    /// Parses both OpenAI's Sign-in-with-ChatGPT `/v1/models` format
    /// (`{"models": [{"slug": "...", "display_name": "...", "visibility": "list", "supported_reasoning_levels": [...], "default_reasoning_level": "..."}]}`)
    /// and the standard Platform format (`{"data": [{"id": "..."}]}`).
    static func parseModels(from data: Data) -> [ChatGPTModel]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let rows = json["models"] as? [[String: Any]] {
            var seen = Set<String>()
            var result: [ChatGPTModel] = []
            for row in rows {
                if let visibility = row["visibility"] as? String, visibility != "list" {
                    continue
                }
                guard let slug = (row["slug"] as? String) ?? (row["id"] as? String),
                      !slug.isEmpty, seen.insert(slug).inserted else { continue }
                let display = (row["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (display?.isEmpty == false) ? display! : slug
                let reasoning = parseReasoningMetadata(from: row)
                result.append(ChatGPTModel(
                    id: slug,
                    name: title,
                    supportedReasoningLevels: reasoning.supported,
                    defaultReasoningLevel: reasoning.defaultLevel
                ))
            }
            return result
        }
        if let rows = json["data"] as? [[String: Any]] {
            var seen = Set<String>()
            var result: [ChatGPTModel] = []
            for row in rows {
                guard let id = row["id"] as? String, !id.isEmpty, seen.insert(id).inserted else { continue }
                let display = (row["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (display?.isEmpty == false) ? display! : id
                let reasoning = parseReasoningMetadata(from: row)
                result.append(ChatGPTModel(
                    id: id,
                    name: title,
                    supportedReasoningLevels: reasoning.supported,
                    defaultReasoningLevel: reasoning.defaultLevel
                ))
            }
            return result
        }
        return nil
    }

    private static func parseReasoningMetadata(from row: [String: Any]) -> (supported: [String]?, defaultLevel: String?) {
        let nested = row["reasoning"] as? [String: Any]
        let rawSupported: [Any]? = (row["supported_reasoning_levels"] as? [Any])
            ?? (row["supported_efforts"] as? [Any])
            ?? (nested?["supported_reasoning_levels"] as? [Any])
            ?? (nested?["supported_efforts"] as? [Any])

        let supported: [String]?
        if let items = rawSupported {
            var seen = Set<String>()
            var extracted: [String] = []
            for item in items {
                let rawToken: String?
                if let text = item as? String {
                    rawToken = text
                } else if let dict = item as? [String: Any] {
                    rawToken = (dict["effort"] as? String)
                        ?? (dict["level"] as? String)
                        ?? (dict["id"] as? String)
                } else {
                    rawToken = nil
                }
                guard let normalized = ReasoningEffortProfile.normalizeEffortToken(rawToken) else { continue }
                if seen.insert(normalized).inserted {
                    extracted.append(normalized)
                }
            }
            let canonical = ReasoningEffortProfile.canonicalLevels.filter { seen.contains($0) }
            let extras = extracted.filter { !ReasoningEffortProfile.canonicalLevels.contains($0) }
            supported = canonical + extras
        } else {
            supported = nil
        }

        let rawDefault = (row["default_reasoning_level"] as? String)
            ?? (row["default_reasoning_effort"] as? String)
            ?? (row["default_effort"] as? String)
            ?? (nested?["default_reasoning_level"] as? String)
            ?? (nested?["default_reasoning_effort"] as? String)
            ?? (nested?["default_effort"] as? String)
        let defaultLevel = ReasoningEffortProfile.normalizeEffortToken(rawDefault)
        return (supported, defaultLevel)
    }

    static func normalizeHostID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("urn:uuid:") { return trimmed }
        return "urn:uuid:\(trimmed)"
    }

    private static func stableHostID() -> String {
        if let existing = SecretStore.get(.chatgptHostID), !existing.isEmpty {
            let normalized = normalizeHostID(existing)
            if normalized != existing {
                SecretStore.set(normalized, for: .chatgptHostID)
            }
            return normalized
        }
        let generated = "urn:uuid:\(UUID().uuidString.lowercased())"
        SecretStore.set(generated, for: .chatgptHostID)
        return generated
    }

    private static func savedClientID() -> String? {
        if let stored = SecretStore.get(.chatgptClientID), stored.hasPrefix("oaiapp_") {
            return stored
        }
        if let fromSession = loadSession()?.clientID, fromSession.hasPrefix("oaiapp_") {
            SecretStore.set(fromSession, for: .chatgptClientID)
            return fromSession
        }
        return nil
    }

    private static func save(_ authSession: ChatGPTSession) {
        if authSession.clientID.hasPrefix("oaiapp_") {
            SecretStore.set(authSession.clientID, for: .chatgptClientID)
        }
        if let data = try? JSONEncoder().encode(authSession),
           let json = String(data: data, encoding: .utf8) {
            SecretStore.set(json, for: .chatgpt)
        }
    }

    static func buildAuthorizeURL(
        clientID: String,
        hostID: String,
        redirectURI: String,
        state: String,
        nonce: String,
        codeChallenge: String
    ) -> URL? {
        var params: [(String, String)] = [
            ("response_type", "code"),
            ("client_id", clientID),
            ("redirect_uri", redirectURI),
            ("scope", scopes),
            ("resource", resourceURI),
            ("state", state),
            ("nonce", nonce),
            ("code_challenge", codeChallenge),
            ("code_challenge_method", "S256"),
        ]
        if clientID == "dynamic_agent_client" {
            params.append(("agent_name_hint", "Stardive"))
            params.append(("ext_agent_host_id", normalizeHostID(hostID)))
        }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=:/?#")
        let query = params.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        return URL(string: "\(authorizeURL.absoluteString)?\(query)")
    }

    // MARK: - Sign In (OAuth 2.0 + PKCE + Dynamic Client Registration)

    func signIn() async throws -> ChatGPTSession {
        let verifier = Self.randomBase64URL(byteCount: 32)
        let challenge = Self.sha256Base64URL(verifier)
        let state = Self.randomBase64URL(byteCount: 16)
        let nonce = Self.randomBase64URL(byteCount: 16)
        let initialClientID = Self.savedClientID() ?? "dynamic_agent_client"

        let loopback = LoopbackRedirectServer(targetScheme: Self.callbackScheme)
        let port: UInt16
        do {
            port = try await loopback.start()
        } catch {
            throw Failure.loopbackFailed
        }
        defer { loopback.stop() }

        let redirectURI = "http://127.0.0.1:\(port)/auth/callback"
        guard let authURL = Self.buildAuthorizeURL(
            clientID: initialClientID,
            hostID: Self.stableHostID(),
            redirectURI: redirectURI,
            state: state,
            nonce: nonce,
            codeChallenge: challenge
        ) else { throw Failure.invalidCallback("无法构造授权链接") }

        let callbackURL = try await Self.presentWebAuth(url: authURL, callbackScheme: Self.callbackScheme)
        let callbackItems = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func param(_ name: String) -> String? { callbackItems.first { $0.name == name }?.value }

        if let oauthError = param("error") {
            let desc = param("error_description") ?? oauthError
            throw Failure.invalidCallback(desc)
        }
        guard param("state") == state else {
            throw Failure.invalidCallback("安全校验 state 不匹配")
        }
        guard let code = param("code"), !code.isEmpty else {
            throw Failure.invalidCallback("未返回授权码")
        }
        let issuedClientID = param("client_id") ?? initialClientID
        if issuedClientID.hasPrefix("oaiapp_") {
            SecretStore.set(issuedClientID, for: .chatgptClientID)
        }
        let authSession = try await exchangeCode(
            code: code,
            clientID: issuedClientID,
            redirectURI: redirectURI,
            verifier: verifier
        )
        Self.save(authSession)
        _ = try? await fetchModels()
        return authSession
    }

    // MARK: - Token Access & Auto-Refresh

    func validAccessToken() async throws -> String {
        guard let current = Self.loadSession() else { throw Failure.notSignedIn }
        guard current.hasPlanUsageScope else { throw Failure.planUsageNotGranted }
        if current.expiresAt > Date().addingTimeInterval(300) {
            return current.accessToken
        }
        guard let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
            throw Failure.refreshFailed("缺少刷新令牌")
        }
        let refreshed = try await refresh(current, refreshToken: refreshToken)
        Self.save(refreshed)
        return refreshed.accessToken
    }

    struct ConnectionCheck: Equatable, Sendable {
        let accepted: Bool
        let message: String
        let models: [ChatGPTModel]
    }

    func fetchModels() async throws -> [ChatGPTModel] {
        let token = try await validAccessToken()
        var request = URLRequest(url: Self.modelsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw Failure.tokenExchangeFailed("无有效服务器响应")
        }
        guard http.statusCode == 200, let models = Self.parseModels(from: data) else {
            let detail = Self.extractErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
            throw Failure.tokenExchangeFailed(detail)
        }
        Self.saveCachedModels(models)
        return models
    }

    func testConnection() async -> ConnectionCheck {
        do {
            let token = try await validAccessToken()
            var request = URLRequest(url: Self.modelsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return ConnectionCheck(accepted: false, message: "无法解析服务器响应，请稍后重试。", models: [])
            }
            switch http.statusCode {
            case 200:
                if let models = Self.parseModels(from: data) {
                    Self.saveCachedModels(models)
                    let msg = models.isEmpty
                        ? "连接成功，授权有效。"
                        : "连接成功，已获取到 \(models.count) 个可用订阅模型。"
                    return ConnectionCheck(accepted: true, message: msg, models: models)
                }
                return ConnectionCheck(accepted: false, message: "服务器返回了未知的模型目录格式（HTTP 200）。", models: [])
            case 401:
                return ConnectionCheck(accepted: false, message: "登录凭证已过期或无效（HTTP 401），请重新登录。", models: [])
            case 403:
                let detail = Self.extractErrorMessage(from: data) ?? ""
                if detail.contains("subscription_sharing_user_not_eligible") {
                    return ConnectionCheck(accepted: false, message: "当前 ChatGPT 账号/工作区暂不支持订阅额度共享（HTTP 403）。", models: [])
                }
                return ConnectionCheck(accepted: false, message: "访问被拒绝（HTTP 403）\(detail.isEmpty ? "" : "：\(detail)")", models: [])
            case 429:
                return ConnectionCheck(accepted: false, message: "请求过于频繁或订阅额度已达上限（HTTP 429）。", models: [])
            default:
                let detail = Self.extractErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
                return ConnectionCheck(accepted: false, message: "连接验证失败（\(detail)）。", models: [])
            }
        } catch let failure as Failure {
            return ConnectionCheck(accepted: false, message: failure.errorDescription ?? "授权状态异常。", models: [])
        } catch {
            return ConnectionCheck(accepted: false, message: "无法连接 OpenAI 服务器，请检查网络。", models: [])
        }
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let err = json["error"] as? [String: Any] {
            let code = err["code"] as? String
            let message = err["message"] as? String
            if let code, let message, !code.isEmpty, !message.isEmpty { return "\(code): \(message)" }
            return message ?? code
        }
        return (json["error_description"] as? String) ?? (json["message"] as? String)
    }

    // MARK: - Token Endpoint

    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let id_token: String?
        let expires_in: Double?
        let scope: String?
        let client_id: String?
    }

    private func exchangeCode(code: String, clientID: String, redirectURI: String, verifier: String) async throws -> ChatGPTSession {
        let params: [(String, String)] = [
            ("grant_type", "authorization_code"),
            ("client_id", clientID),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("code_verifier", verifier),
            ("resource", Self.resourceURI),
        ]
        let response = try await postForm(params, onFailure: Failure.tokenExchangeFailed)
        let scopes = (response.scope ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        let grantedPlan = scopes.isEmpty || scopes.contains("chatgpt.tokens.use.direct")
        let finalClientID = (response.client_id?.hasPrefix("oaiapp_") == true) ? response.client_id! : clientID
        return ChatGPTSession(
            clientID: finalClientID,
            accessToken: response.access_token,
            refreshToken: response.refresh_token,
            expiresAt: Date().addingTimeInterval(max(60, response.expires_in ?? 3600)),
            email: response.id_token.flatMap(Self.extractEmail(fromJWT:)),
            hasPlanUsageScope: grantedPlan
        )
    }

    private func refresh(_ current: ChatGPTSession, refreshToken: String) async throws -> ChatGPTSession {
        let params: [(String, String)] = [
            ("grant_type", "refresh_token"),
            ("client_id", current.clientID),
            ("refresh_token", refreshToken),
            ("resource", Self.resourceURI),
        ]
        let response = try await postForm(params, onFailure: Failure.refreshFailed)
        let scopes = (response.scope ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        let grantedPlan = scopes.isEmpty ? current.hasPlanUsageScope : scopes.contains("chatgpt.tokens.use.direct")
        return ChatGPTSession(
            clientID: current.clientID,
            accessToken: response.access_token,
            refreshToken: response.refresh_token ?? current.refreshToken,
            expiresAt: Date().addingTimeInterval(max(60, response.expires_in ?? 3600)),
            email: response.id_token.flatMap(Self.extractEmail(fromJWT:)) ?? current.email,
            hasPlanUsageScope: grantedPlan
        )
    }

    private func postForm(_ params: [(String, String)], onFailure: (String) -> Failure) async throws -> TokenResponse {
        var request = URLRequest(url: Self.tokenURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        let body = params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        request.httpBody = Data(body.utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw onFailure("无有效服务器响应") }
        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                .flatMap { ($0["error_description"] as? String) ?? ($0["error"] as? String) }
                ?? "HTTP \(http.statusCode)"
            throw onFailure(msg)
        }
        do {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            throw onFailure("无法解析令牌 JSON")
        }
    }

    // MARK: - ASWebAuthenticationSession Bridge

    @MainActor
    private static func presentWebAuth(url: URL, callbackScheme: String) async throws -> URL {
        let contextProvider = AuthPresentationContext()
        return try await withCheckedThrowingContinuation { continuation in
            let authSession = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callbackURL, error in
                withExtendedLifetime(contextProvider) {
                    if let callbackURL {
                        continuation.resume(returning: callbackURL)
                    } else if let authError = error as? ASWebAuthenticationSessionError, authError.code == .canceledLogin {
                        continuation.resume(throwing: Failure.cancelled)
                    } else {
                        continuation.resume(throwing: Failure.invalidCallback(error?.localizedDescription ?? "未知错误"))
                    }
                }
            }
            authSession.presentationContextProvider = contextProvider
            authSession.prefersEphemeralWebBrowserSession = false
            if !authSession.start() {
                continuation.resume(throwing: Failure.invalidCallback("无法打开系统登录页"))
            }
        }
    }

    // MARK: - Helpers

    static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64URL(Data(bytes))
    }

    static func sha256Base64URL(_ input: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(input.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func extractEmail(fromJWT jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = payload.count % 4
        if remainder > 0 { payload += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (json["email"] as? String) ?? (json["name"] as? String)
    }
}

@MainActor
private final class AuthPresentationContext: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? ASPresentationAnchor()
    }
}

/// Minimal loopback HTTP server on `127.0.0.1:<ephemeral>` that redirects OpenAI's OAuth
/// loopback callback into `stardive://auth/callback?...` so `ASWebAuthenticationSession` catches it.
private final class LoopbackRedirectServer: @unchecked Sendable {
    private let targetScheme: String
    private let queue = DispatchQueue(label: "stardive.chatgpt.oauth.loopback")
    private var listener: NWListener?

    init(targetScheme: String) {
        self.targetScheme = targetScheme
    }

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        let scheme = targetScheme

        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let raw = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let firstLine = raw.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
                let pathAndQuery = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let path = pathAndQuery.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
                guard path == "/auth/callback" else {
                    let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(notFound.utf8), completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                    return
                }
                let query = pathAndQuery.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
                let location = query.isEmpty ? "\(scheme)://auth/callback" : "\(scheme)://auth/callback?\(query)"
                let response = "HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }

        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    if let port = listener.port?.rawValue, port > 0 {
                        resumed = true
                        continuation.resume(returning: port)
                    }
                case .failed(let error):
                    resumed = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }
}
