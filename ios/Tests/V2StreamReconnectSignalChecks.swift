// Standalone check for the shared stream's early reconnect signal.
// Compile with Swift 6.2:
// swiftc -o /tmp/stream-reconnect-check \
//   'Agents Anywhere/Agents Anywhere/Business/V2StreamCoordinator.swift' \
//   Tests/V2StreamReconnectSignalChecks.swift
// /tmp/stream-reconnect-check
import Foundation

#if os(Linux)
extension String { init(localized value: String) { self = value } }
#endif

typealias V2SessionID = String
struct V2SessionMeta {}
struct V2DashboardSnapshot { let type: String; let sessions: [V2SessionMeta] }
struct V2NetworkStatus {
    enum Availability { case offline, online }
    let availability: Availability
}
enum JSONValue: Equatable { case null }
struct V2SessionEvent {
    let sessionId: String
    let eventId: String
    var wireBytes: Int = 0
    var type: String = "session.subscribed"
    init(sessionId: String, eventId: String, wireBytes: Int) {
        self.sessionId = sessionId; self.eventId = eventId; self.wireBytes = wireBytes
    }
    init(protocolVersion: String, eventId: String, sequence: Int, cursor: String,
         type: String, sessionId: String, emittedAt: String, payload: JSONValue) {
        self.sessionId = sessionId
        self.eventId = eventId
        self.type = type
        self.wireBytes = 0
    }
    static func subscribedMarker(sessionId: String) -> Self {
        Self(sessionId: sessionId, eventId: "subscribed", wireBytes: 1)
    }
}
enum HTTPError: Error { case streamOverflow, unauthorized, streamOverflowForTest }
struct V2ClientFailure {
    enum Kind { case cancelled, transient, authentication }
    let kind: Kind
    let permitsAutomaticReconnect: Bool
    init(_ error: Error) {
        if let error = error as? HTTPError, case .unauthorized = error {
            kind = .authentication; permitsAutomaticReconnect = false
        } else {
            kind = .transient; permitsAutomaticReconnect = true
        }
    }
}
@MainActor final class TimelineTrace {
    static let shared = TimelineTrace()
    func record(_ kind: String, _ detail: String) {}
}
enum V2RealtimeScope { case dashboard }
struct Ticket { let ticket = "ticket" }
protocol V2RealtimeAPIProtocol { func ticket(clientId: String, scope: V2RealtimeScope) async throws -> Ticket }
struct FakeRealtime: V2RealtimeAPIProtocol {
    func ticket(clientId: String, scope: V2RealtimeScope) async throws -> Ticket { Ticket() }
}
enum V2StreamFrame {
    case keepalive, ready(serverTime: String), dashboard(V2DashboardSnapshot), session(V2SessionEvent)
}
@MainActor final class FakeSocket {
    var continuation: AsyncThrowingStream<V2StreamFrame, Error>.Continuation?
    func stream() -> AsyncThrowingStream<V2StreamFrame, Error> {
        let pair = AsyncThrowingStream<V2StreamFrame, Error>.makeStream()
        continuation = pair.continuation
        return pair.stream
    }
}
@MainActor struct V2StreamAPI {
    let socket: FakeSocket
    func stream(ticket: String) throws -> AsyncThrowingStream<V2StreamFrame, Error> { socket.stream() }
}

@main
struct V2StreamReconnectSignalChecks {
    @MainActor static func waitForSocket(_ socket: FakeSocket) async throws {
        for _ in 0..<200 {
            if socket.continuation != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        fatalError("socket did not start")
    }

    @MainActor static func main() async throws {
        let socket = FakeSocket()
        let coordinator = V2StreamCoordinator(realtimeAPI: FakeRealtime(), streamAPI: V2StreamAPI(socket: socket))
        let subscription = Task { try await coordinator.sessionUpdates(id: "stale") }
        try await waitForSocket(socket)
        socket.continuation?.yield(.ready(serverTime: ""))
        let stream = try await subscription.value
        var iterator = stream.makeAsyncIterator()
        let subscribed = try await iterator.next()
        precondition(subscribed?.type == "session.subscribed")

        // A retryable transport failure must not leave the page claiming a live
        // subscription until the 60 s watchdog: the coordinator tells observers
        // it is reconnecting before sleeping through its backoff.
        socket.continuation?.finish(throwing: URLError(.networkConnectionLost))
        let signal = try await iterator.next()
        precondition(signal?.type == "session.reconnecting",
            "the retry backoff must surface an immediate reconnecting signal")

        coordinator.invalidate()
        print("Realtime reconnect signal checks passed")
    }
}
