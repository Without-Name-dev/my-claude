import Foundation
import Synchronization

nonisolated protocol AuthTokenProvider: Sendable {
    func accessToken() async throws -> String?

    /// True when the request authenticates with the shared account cookie jar
    /// instead of an `Authorization: Bearer` header. Account sessions rely on
    /// the HttpOnly `rcs_session` cookie; attaching a stale Bearer token would
    /// make the server prefer it over the cookie.
    var usesAccountCookie: Bool { get }
}

nonisolated extension AuthTokenProvider {
    var usesAccountCookie: Bool { false }
}

nonisolated struct StaticAuthTokenProvider: AuthTokenProvider {
    let token: String?

    func accessToken() async throws -> String? {
        token
    }
}

/// A token refresh changes authentication for the next request without replacing
/// the account's repositories, drafts, pagination or active navigation state.
nonisolated final class MutableAuthTokenProvider: AuthTokenProvider {
    private let token: Mutex<String?>
    init(token: String) { self.token = Mutex(token) }
    func update(_ token: String?) { self.token.withLock { $0 = token } }
    func accessToken() async throws -> String? { token.withLock { $0 } }
}

/// Account sessions carry no bearer credential. Requests are authenticated by
/// the `rcs_session` cookie that `URLSession` attaches from `HTTPCookieStorage`.
nonisolated struct AccountCookieAuthTokenProvider: AuthTokenProvider {
    var usesAccountCookie: Bool { true }

    func accessToken() async throws -> String? { nil }
}
