// Standalone checks that wire timestamps are compared as instants, not text.
// Compile with Swift 6.2:
// swiftc -o /tmp/timestamp-check \
//   'Agents Anywhere/Agents Anywhere/Domain/Common/V2Timestamp.swift' \
//   Tests/V2TimestampChecks.swift
// /tmp/timestamp-check
import Foundation

@main
struct V2TimestampChecks {
    static func main() {
        let plain = V2Timestamp.seconds("2026-01-01T00:00:00Z")!
        let fractional = V2Timestamp.seconds("2026-01-01T00:00:00.500Z")!
        precondition(fractional == plain + 0.5, "fractional and plain ISO 8601 must parse")

        // Lexicographic comparison gets this backwards: "." sorts before "Z",
        // so the later instant looks older as a string. Dashboard merges must
        // use the parsed values instead.
        let plainRaw = "2026-01-01T00:00:00Z"
        let fractionalRaw = "2026-01-01T00:00:00.500Z"
        precondition(plainRaw > fractionalRaw, "string order disagrees with time order")
        precondition(V2Timestamp.seconds(fractionalRaw)! > V2Timestamp.seconds(plainRaw)!,
            "parsed order must follow the actual instant")

        precondition(V2Timestamp.seconds(nil) == nil)
        precondition(V2Timestamp.seconds("not-a-date") == nil)
        print("Timestamp checks passed")
    }
}
