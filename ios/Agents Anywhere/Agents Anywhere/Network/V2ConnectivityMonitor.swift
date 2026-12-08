import Foundation
import Network
import Observation

nonisolated struct V2NetworkStatus: Hashable, Sendable {
    enum Availability: Hashable, Sendable { case unknown, online, offline }
    var availability: Availability = .unknown
    var isExpensive = false
    var isConstrained = false
}

/// Write admission is a property of the device path only.
///
/// Dashboard freshness describes how current the cached projection is; it is
/// not evidence that the server is unreachable. Treating "the last snapshot
/// has not arrived yet" as offline used to disable sends and mutations on a
/// perfectly healthy connection. A stale dashboard may still attempt the
/// write and report a definite failure or an uncertain outcome.
nonisolated enum V2WriteGate {
    static func permitsAttempt(isValid: Bool, dashboardIsFresh: Bool, network: V2NetworkStatus) -> Bool {
        // Kept in the signature so callers state the distinction explicitly;
        // freshness must never participate in the decision.
        _ = dashboardIsFresh
        return isValid && network.availability != .offline
    }
}

/// Path availability is a scheduling hint, not proof that this server is reachable.
@MainActor @Observable
final class V2ConnectivityMonitor {
    private(set) var status = V2NetworkStatus()
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored var onChange: ((V2NetworkStatus) -> Void)?

    func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            let status = V2NetworkStatus(
                availability: path.status == .satisfied ? .online : .offline,
                isExpensive: path.isExpensive, isConstrained: path.isConstrained
            )
            Task { @MainActor [weak self, weak monitor] in
                guard let self, let monitor, self.monitor === monitor, self.status != status else { return }
                self.status = status
                self.onChange?(status)
            }
        }
        monitor.start(queue: DispatchQueue(label: "app.agentsanywhere.connectivity"))
    }

    func stop() { monitor?.cancel(); monitor = nil }
}
