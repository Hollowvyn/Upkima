import Foundation

/// A read-only projection. Refreshing this value never requests a scan.
package struct WatchHealth: Sendable, Equatable {
    package var lastCheck: Date?
    package var scanningSince: Date?
    package var lastMilliseconds = 0
    package var scans = 0
    package var settling = 0
    package var transfers = 0
    package var queued = 0
    package var retries = 0
    package var disconnected = false
    package var stopped = false
    package init() {}

    package var pending: Int { settling + transfers + queued + retries }

    package func isStalled(at now: Date) -> Bool {
        guard !stopped, !disconnected, let date = scanningSince ?? lastCheck else { return false }
        return now.timeIntervalSince(date) >= 120
    }

    package func status(at now: Date) -> String {
        if disconnected { return "Waiting for drive" }
        if stopped { return "Access needs review" }
        if isStalled(at: now) { return "Watch stalled" }
        if let start = scanningSince, now.timeIntervalSince(start) >= 10 { return "Slow scan" }
        if retries > 0 { return "Retrying" }
        if transfers > 0 { return "Waiting for transfer" }
        if settling > 0 { return "Settling" }
        if queued > 0 { return "Processing" }
        return lastCheck == nil ? "Starting" : "Watching"
    }

    package func summary(at now: Date) -> String {
        let check = lastCheck?.formatted(date: .omitted, time: .standard) ?? "—"
        return "\(status(at: now))  ·  \(pending) pending  ·  Last check \(check)"
    }

    package static func diagnostics(_ samples: [Self]) -> [String: Int] {
        ["completedScans": samples.reduce(0) { $0 + $1.scans },
         "maxLatestScanMilliseconds": samples.map(\.lastMilliseconds).max() ?? 0,
         "pendingFiles": samples.reduce(0) { $0 + $1.pending },
         "queuedFiles": samples.reduce(0) { $0 + $1.queued },
         "retryingFiles": samples.reduce(0) { $0 + $1.retries },
         "waitingDrives": samples.filter(\.disconnected).count]
    }
}
