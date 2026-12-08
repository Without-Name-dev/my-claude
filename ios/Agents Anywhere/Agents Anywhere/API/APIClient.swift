import Foundation

enum APIClientError: LocalizedError {
    case invalidServerURL
    case invalidResponse
    case server(status: Int, detail: String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return String(localized: "Enter a valid server URL.")
        case .invalidResponse:
            return String(localized: "The server returned an invalid response.")
        case let .server(_, detail):
            return detail
        case let .decoding(detail):
            return detail
        }
    }
}

struct APIClient {
    let serverURL: URL
    var session: URLSession = Self.authenticationSession
    private static let authenticationSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        return URLSession(configuration: config)
    }()

    /// Account sessions live in the shared cookie jar, not in a Bearer token.
    /// `URLSessionConfiguration.default` persists cookies across launches and
    /// hands them to every session that shares `HTTPCookieStorage.shared`,
    /// including the V2 transport and large-transfer sessions.
    private static let accountSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = .shared
        config.httpShouldSetCookies = true
        // The app never relies on a browser "main document"; accept the
        // server's Set-Cookie for the host it just called.
        config.httpCookieAcceptPolicy = .always
        // Login and logout must fail fast so the form can show a network
        // error; waiting for connectivity indefinitely looks like a hang.
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        // `/web/auth/me` is an authentication check; a cached answer would
        // mask an expired or revoked session.
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private static let accountCookieNames: Set<String> = ["rcs_session", "__Host-rcs_session"]

    init(serverURL: URL) {
        self.serverURL = serverURL.normalizedServerURL()
    }

    func health() async throws -> HealthResponse {
        try await request("/health")
    }

    func authConfig() async throws -> AuthConfig {
        try await request("/auth/config")
    }

    func login(email: String, password: String) async throws -> AuthResponse {
        try await request(
            "/auth/login",
            method: "POST",
            body: ["email": email.trimmingCharacters(in: .whitespacesAndNewlines), "password": password],
        )
    }

    /// Public, unauthenticated; returns nil when the server has no enabled announcement.
    func announcement() async throws -> PublicAnnouncement? {
        let response: PublicAnnouncementResponse = try await request("/announcement")
        return response.announcement.flatMap { value in
            value.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || value.publishedDate == nil ? nil : value
        }
    }

    func me(token: String) async throws -> AuthMe {
        try await request("/auth/me", token: token)
    }

    // MARK: - Account session (username/password + HttpOnly cookie)

    /// Signs in to the Web account API. The server answers with
    /// `Set-Cookie: rcs_session=…` (HttpOnly, SameSite=Lax); the shared cookie
    /// jar stores it automatically, and the follow-up `accountMe()` proves the
    /// cookie actually authenticates before the caller persists anything.
    ///
    /// No `Authorization` header is attached on this path. OAuth flows keep
    /// using `oauthToken` + `me(token:)` unchanged.
    static func accountLogin(serverURL: URL, username: String, password: String) async throws -> AccountUser {
        try await APIClient(serverURL: serverURL).accountLogin(username: username, password: password)
    }

    func accountLogin(username: String, password: String) async throws -> AccountUser {
        let body = AccountCredentials(
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password
        )
        let response: AccountLoginResponse = try await webRequest(
            "/web/auth/login",
            method: "POST",
            body: body
        )
        // URLSession stores the HttpOnly `Set-Cookie` in the shared jar; make
        // that requirement explicit instead of letting the follow-up
        // `/web/auth/me` fail later with a generic message.
        guard Self.hasAccountCookie(for: serverURL) else {
            throw AccountSignInError.missingSessionCookie
        }
        return response.user
    }

    /// Verifies the account cookie and returns the authoritative profile.
    /// A 401 here means the session expired or was revoked.
    func accountMe() async throws -> AccountUser {
        let response: AccountMeResponse = try await webRequest("/web/auth/me")
        return response.user
    }

    /// Revokes the server-side session (best effort) and always clears the
    /// local account cookie. A network failure must not leave a stale cookie
    /// that makes the next launch look signed in.
    func logout() async {
        let _: AccountOKResponse? = try? await webRequest(
            "/web/auth/logout",
            method: "POST",
            body: EmptyBody()
        )
        Self.clearAccountCookies(for: serverURL)
    }

    /// A cookie is the only account credential; its presence lets a cold
    /// launch skip the login screen until `/web/auth/me` rejects it.
    static func hasAccountCookie(for serverURL: URL) -> Bool {
        let storage = HTTPCookieStorage.shared
        let cookies = storage.cookies(for: serverURL.normalizedServerURL()) ?? []
        guard cookies.contains(where: { Self.accountCookieNames.contains($0.name) }) else {
            // Domain cookies (for example `.example.com`) are not always
            // returned by `cookies(for:)`; fall back to a domain match.
            return (storage.cookies ?? []).contains {
                Self.accountCookieNames.contains($0.name) && Self.cookieDomain($0.domain, matches: serverURL.host)
            }
        }
        return true
    }

    /// Removes account session cookies for this server. Only the session
    /// cookie names are removed, so unrelated host cookies survive.
    static func clearAccountCookies(for serverURL: URL) {
        let storage = HTTPCookieStorage.shared
        let host = serverURL.host
        let all = storage.cookies ?? []
        for cookie in all where Self.accountCookieNames.contains(cookie.name) {
            if Self.cookieDomain(cookie.domain, matches: host) {
                storage.deleteCookie(cookie)
            }
        }
    }

    private static func cookieDomain(_ domain: String, matches host: String?) -> Bool {
        guard let host, !host.isEmpty else { return false }
        let normalizedHost = host.lowercased()
        let normalizedDomain = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !normalizedDomain.isEmpty else { return false }
        return normalizedHost == normalizedDomain
            || normalizedHost.hasSuffix(".\(normalizedDomain)")
    }

    private struct AccountCredentials: Encodable {
        let username: String
        let password: String
    }

    private struct AccountErrorEnvelope: Decodable {
        struct Payload: Decodable {
            let type: String?
            let code: String?
            let message: String?
        }

        let error: Payload
    }

    /// JSON request against the Web account API. Deliberately separate from
    /// `request(_:…)`: account paths are not under `/api/v2`, and this path
    /// never attaches a Bearer token — the shared HttpOnly cookie is the
    /// credential.
    private func webRequest<Response: Decodable>(
        _ path: String,
        method: String = "GET",
        body: Encodable? = nil
    ) async throws -> Response {
        guard let url = URL(string: path, relativeTo: serverURL)?.absoluteURL else {
            throw APIClientError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(AnyEncodable(body))
        }

        let (data, response) = try await Self.accountSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw APIClientError.invalidResponse
        }
        guard 200..<300 ~= http.statusCode else {
            let payload = try? JSONDecoder().decode(AccountErrorEnvelope.self, from: data).error
            throw AccountAuthError(
                status: http.statusCode,
                code: payload?.code ?? payload?.type ?? "http_\(http.statusCode)",
                message: payload?.message ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
                retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0) }
            )
        }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch let error as DecodingError {
            throw APIClientError.decoding(error.v2Description)
        }
    }

    func oauthToken(code: String, codeVerifier: String) async throws -> OAuthTokenResponse {
        guard let url = URL(string: v2APIPath("/oauth/token"), relativeTo: serverURL)?.absoluteURL else {
            throw APIClientError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = [
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "client_id", value: "agents-anywhere-mobile"),
            URLQueryItem(name: "redirect_uri", value: "agents-anywhere://oauth/callback"),
            URLQueryItem(name: "code_verifier", value: codeVerifier),
        ]
        request.httpBody = body.percentEncodedQuery?.data(using: .utf8)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw APIClientError.invalidResponse
        }
        guard 200..<300 ~= http.statusCode else {
            let detail = (try? JSONDecoder().decode(APIErrorResponse.self, from: data).message)
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw APIClientError.server(status: http.statusCode, detail: detail)
        }
        return try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
    }

    func requestMobileLogin(payload: MobileLoginPayload, deviceName: String) async throws -> MobileLoginStatusResponse {
        try await request(
            "/auth/mobile-login/request",
            method: "POST",
            body: MobileLoginRequest(
                userId: payload.userId,
                loginToken: payload.loginToken,
                deviceName: deviceName,
            ),
        )
    }

    func mobileLoginStatus(payload: MobileLoginPayload) async throws -> MobileLoginStatusResponse {
        try await request(
            "/auth/mobile-login/status",
            method: "POST",
            body: MobileLoginStatusRequest(loginToken: payload.loginToken),
        )
    }

    func exchangeMobileLogin(payload: MobileLoginPayload) async throws -> MobileLoginExchangeResponse {
        try await request(
            "/auth/mobile-login/exchange",
            method: "POST",
            body: MobileLoginExchangeRequest(
                userId: payload.userId,
                loginToken: payload.loginToken,
            ),
        )
    }

    private func request<Response: Decodable>(
        _ path: String,
        method: String = "GET",
        body: Encodable? = nil,
        token: String? = nil,
    ) async throws -> Response {
        guard let url = URL(string: v2APIPath(path), relativeTo: serverURL)?.absoluteURL else {
            throw APIClientError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(AnyEncodable(body))
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw APIClientError.invalidResponse
        }
        guard 200..<300 ~= http.statusCode else {
            let detail = (try? JSONDecoder().decode(APIErrorResponse.self, from: data).message)
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw APIClientError.server(status: http.statusCode, detail: detail)
        }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch let error as DecodingError {
            throw APIClientError.decoding(error.v2Description)
        }
    }
}

private struct AnyEncodable: Encodable {
    private let encodeValue: (Encoder) throws -> Void

    init(_ value: Encodable) {
        self.encodeValue = value.encode
    }

    func encode(to encoder: Encoder) throws {
        try encodeValue(encoder)
    }
}

private struct EmptyBody: Encodable {}

extension URL {
    func normalizedServerURL() -> URL {
        normalizedV2ServerURL()
    }
}

extension URL {
    static func agentsServer(from value: String) throws -> URL {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw APIClientError.invalidServerURL }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: withScheme), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            throw APIClientError.invalidServerURL
        }
        return url.normalizedServerURL()
    }
}
