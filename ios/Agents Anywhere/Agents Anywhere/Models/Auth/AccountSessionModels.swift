import Foundation

/// Account identity returned by the Web account API (`/web/auth/*`).
///
/// This is the server's `accounts.db users` record — the single source of
/// human identity for the account rollout. It is deliberately separate from
/// the legacy V2 `AuthMe` profile: an account has a username and an admin
/// flag, not an email/display-name pair. `authMe` adapts it for the existing
/// signed-in UI so account sessions and OAuth compatibility sessions can share
/// the same views.
struct AccountUser: Decodable, Equatable {
    let id: String
    let username: String
    let isAdmin: Bool
    let disabled: Bool?
    let mustChangePassword: Bool?
    let devicesAssigned: Int?

    /// The subset `/web/auth/login` returns carries no `disabled` field; the
    /// verified `/web/auth/me` answer does. Absent means "not revoked".
    var isDisabled: Bool { disabled ?? false }
    var needsPasswordChange: Bool { mustChangePassword ?? false }

    var authMe: AuthMe {
        AuthMe(
            userId: id,
            email: nil,
            displayName: username,
            emailVerified: true,
            role: isAdmin ? .admin : .member,
            disabled: isDisabled,
            avatar: nil,
            serverTime: ISO8601DateFormatter().string(from: Date())
        )
    }
}

struct AccountLoginResponse: Decodable {
    let ok: Bool
    let user: AccountUser
}

struct AccountMeResponse: Decodable {
    let ok: Bool
    let user: AccountUser
}

struct AccountOKResponse: Decodable {
    let ok: Bool
}

/// A non-2xx answer from the Web account API.
///
/// `code` keeps the server's machine-readable `error.type` (or `error.code`
/// when a route sends one) so callers can distinguish a locked login from an
/// expired session without parsing localized copy. Network failures use
/// `URLError` instead, which is how the app tells "session expired" apart from
/// "the server could not be reached".
nonisolated struct AccountAuthError: Error, LocalizedError, Equatable, Sendable {
    let status: Int
    let code: String
    let message: String
    let retryAfter: TimeInterval?

    var isSessionExpired: Bool { status == 401 }
    var isLocked: Bool { status == 429 || code == "rate_limited" }
    /// The server never reveals whether the username exists; a 401 from the
    /// login route is an ordinary credential failure, not an expired session.
    var isCredentialFailure: Bool { status == 401 }
    var errorDescription: String? { message }
}

enum AccountSignInError: LocalizedError, Equatable {
    case mustChangePassword
    case missingSessionCookie
    case sessionIdentityMismatch

    var errorDescription: String? {
        switch self {
        case .mustChangePassword:
            return String(localized: "This account must change its password in the web console before it can be used here.")
        case .missingSessionCookie:
            return String(localized: "The server accepted the login but did not set a session cookie. Check that the account API is served over HTTPS with cookies enabled.")
        case .sessionIdentityMismatch:
            return String(localized: "The verified session belongs to a different account than the one that just signed in. Clear the app's cookies and try again.")
        }
    }
}
