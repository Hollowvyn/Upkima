import Foundation

struct UpdateSchedule {
    private static let retryInterval: TimeInterval = 3_600

    static func deadline(cadence: ScanCadence, lastSuccess: Date?, lastFailure: Date?, now: Date) -> Date? {
        guard let interval = cadence.interval else { return nil }
        // A manual check also counts as the day's check. Back off on failures.
        let success = lastSuccess.map { min($0, now).addingTimeInterval(interval) }
        let retry = lastFailure.map { min($0, now).addingTimeInterval(retryInterval) }
        return [success, retry].compactMap { $0 }.max() ?? now
    }
}

@MainActor
final class UpdateScheduler {
    private var alarm: Task<Void, Never>?

    func replace(after delay: TimeInterval, run: @escaping @MainActor () -> Void) {
        cancel()
        alarm = Task {
            do { try await Task.sleep(for: .seconds(delay), tolerance: .seconds(5)) }
            catch { return }
            run()
        }
    }

    func cancel() {
        alarm?.cancel()
        alarm = nil
    }

    deinit { alarm?.cancel() }
}
