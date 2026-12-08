// Standalone check for the write-admission rule. Compile with Swift 6.2:
// swiftc -o /tmp/write-gate-check \
//   'Agents Anywhere/Agents Anywhere/Network/V2ConnectivityMonitor.swift' \
//   Tests/WriteGateChecks.swift
// /tmp/write-gate-check
import Foundation

@main
struct WriteGateChecks {
    static func main() {
        let online = V2NetworkStatus(availability: .online)
        let offline = V2NetworkStatus(availability: .offline)
        let unknown = V2NetworkStatus(availability: .unknown)

        // The regression: a dashboard that has not refreshed yet (isFresh ==
        // false) must not make a reachable server read-only.
        precondition(V2WriteGate.permitsAttempt(isValid: true, dashboardIsFresh: false, network: online),
            "a stale dashboard with a live path must still allow a write attempt")

        // Freshness is irrelevant; only a confirmed path outage blocks.
        precondition(V2WriteGate.permitsAttempt(isValid: true, dashboardIsFresh: true, network: online),
            "a fresh dashboard on a live path must allow a write attempt")
        precondition(!V2WriteGate.permitsAttempt(isValid: true, dashboardIsFresh: true, network: offline),
            "an offline path must block the write attempt")
        precondition(!V2WriteGate.permitsAttempt(isValid: true, dashboardIsFresh: false, network: offline),
            "freshness must not re-enable writes on an offline path")
        precondition(!V2WriteGate.permitsAttempt(isValid: false, dashboardIsFresh: true, network: online),
            "an invalid repository must not admit writes")

        // Unknown is not a confirmed outage; the attempt may surface a real
        // error (definite rejection or uncertain outcome).
        precondition(V2WriteGate.permitsAttempt(isValid: true, dashboardIsFresh: false, network: unknown),
            "unknown path state must not be treated as offline")

        print("write gate checks passed")
    }
}
