// Standalone check for the shared V2 401-only authentication rule that
// AppState relies on. A 403 is an authorization decision: it must not sign the
// account out (account rollout requirement).
// Compile with Swift 6.2:
// swiftc -o /tmp/client-failure-check \
//   'Agents Anywhere/Agents Anywhere/Domain/Common/V2ClientFailure.swift' \
//   'Agents Anywhere/Agents Anywhere/Domain/Common/JSONValue.swift' \
//   'Agents Anywhere/Agents Anywhere/Network/HTTPError.swift' \
//   Tests/V2ClientFailureChecks.swift
// /tmp/client-failure-check
import Foundation

#if os(Linux)
extension String { init(localized value: String) { self = value } }
#endif

// Minimal stand-ins for types V2ClientFailure mentions but this check does not
// exercise; the HTTPError mapping under test is the real file.
extension DecodingError {
    var v2Description: String { "decoding" }
}
enum V2BusinessError: Error { case emptyMessage }
struct V2RuntimeError: Error { let code: String? }

@main
struct V2ClientFailureChecks {
    static func main() {
        precondition(V2ClientFailure(HTTPError.unauthorized).kind == .authentication,
            "HTTPError.unauthorized must be an authentication failure")
        precondition(V2ClientFailure(HTTPError.server(statusCode: 401, message: "expired")).kind == .authentication,
            "401 must be an authentication failure")
        precondition(V2ClientFailure(HTTPError.server(statusCode: 403, message: "forbidden")).kind == .rejected,
            "403 is an authorization decision, not an expired session")
        precondition(!V2ClientFailure(HTTPError.unauthorized).permitsAutomaticReconnect,
            "an authentication failure must not reconnect")
        precondition(V2ClientFailure(HTTPError.server(statusCode: 500, message: "boom")).kind == .transient,
            "5xx stays transient")
        precondition(V2ClientFailure(HTTPError.server(statusCode: 404, message: "gone")).kind == .unavailable,
            "404 is unavailable, not authentication")
        precondition(V2ClientFailure(HTTPError.server(statusCode: 400, message: "bad")).kind == .rejected,
            "400 is rejected, not authentication")
        print("V2 client failure checks passed")
    }
}
