import Darwin
import Foundation
import MacFileSystem
import RuleCore

/// The shell wrapper supplies an isolated working directory and cleans it on exit.
@main @MainActor
struct Measure {
    private static func cpuMilliseconds() throws -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw RuleError("getrusage failed") }
        let seconds = usage.ru_utime.tv_sec + usage.ru_stime.tv_sec
        let micros = usage.ru_utime.tv_usec + usage.ru_stime.tv_usec
        return 1_000 * Double(seconds) + Double(micros) / 1_000
    }

    static func main() async throws {
        let directory = URL(filePath: FileManager.default.currentDirectoryPath)
            .resolvingSymlinksInPath().appending(component: "Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        for index in 0..<10_000 {
            let name = index == 0 ? "invoice.pdf" : "note-\(index).txt"
            try Data().write(to: directory.appending(component: name))
        }
        var folder = try WatchedFolder.selected(path: directory.path)
        let rule = Rule(name: "Invoices", extensions: ["pdf"], destination: "Filed")
        folder.rules = [rule]
        let files = try WatchRoot(folder: folder).snapshot()
        guard files.count == 10_000 else { throw RuleError("Incomplete fixture") }

        print("10,000 files | process CPU in milliseconds | warm inventory | new files only")
        if CommandLine.arguments.dropFirst().first == "--arrival" {
            try await measureArrivals(folder, directory: directory)
            return
        }
        if CommandLine.arguments.dropFirst().first == "--idle" {
            print("Observe the isolated watcher for 130 seconds. PID \(getpid())")
            fflush(nil)
            try await measureWatch(folder, seconds: 130)
            return
        }

        var ranked = rule
        ranked.keepNewest = 1
        var timed = Rule(name: "Old notes", extensions: ["txt"], destination: "Archive")
        var age = Conditions()
        age.age = .older
        age.days = "7"
        timed.conditions = age

        for trial in 1...3 {
            try await measureWatch(folder, seconds: 3)
            let start = try cpuMilliseconds()
            let sample = try await DraftPreview.load(folder: folder, rule: ranked)
            let sampled = try cpuMilliseconds()
            guard sample.checked == files.count, sample.protectedCount == 1, sample.total == 0 else {
                throw RuleError("Unexpected ranked sample")
            }
            var evaluation = TimeEvaluation([timed])
            let now = Date()
            for _ in 0..<10 {
                guard evaluation.ready([], among: files, now: now).isEmpty else {
                    throw RuleError("Unexpected change in age rule")
                }
            }
            let end = try cpuMilliseconds()
            print(String(format: "trial %d | ranked sample %.2f ms | 10 age evaluations %.2f ms",
                         trial, sampled - start, end - sampled))
        }
    }

    private static func measureArrivals(_ folder: WatchedFolder, directory: URL) async throws {
        var arrivals: [String] = []
        var issue: String?
        let watcher = ArrivalWatcher(
            onArrival: { _, names in arrivals.append(contentsOf: names) },
            onIssue: { _, message in issue = message }
        )
        try await watcher.start(folder)
        defer { watcher.stop(folder.id) }
        for trial in 1...3 {
            let name = "new-\(trial).pdf"
            let start = try cpuMilliseconds()
            let began = ContinuousClock.now
            try Data().write(to: directory.appending(component: name))
            while arrivals.isEmpty && issue == nil && began.duration(to: .now) < .seconds(10) {
                try await Task.sleep(for: .milliseconds(50))
            }
            let cpu = try cpuMilliseconds() - start
            if let issue { throw RuleError(issue) }
            guard arrivals == [name], watcher.isCurrent(folderID: folder.id, filename: name) else {
                throw RuleError("Expected a single settled arrival")
            }
            arrivals.removeAll()
            print(String(format: "arrival %d | %.2f ms CPU", trial, cpu), "| elapsed", began.duration(to: .now))
        }
    }

    private static func measureWatch(_ folder: WatchedFolder, seconds: Int) async throws {
        // ArrivalWatcher consults the injected clock once per accepted follow-up inventory.
        var inspections = 0
        var delivered = 0
        var issue: String?
        let started = ContinuousClock.now
        var offsets: [Duration] = []
        let watcher = ArrivalWatcher(
            now: {
                inspections += 1
                if offsets.count < 8 { offsets.append(started.duration(to: .now)) }
                return Date()
            },
            onArrival: { _, names in delivered += names.count },
            onIssue: { _, message in issue = message }
        )
        defer { watcher.stop(folder.id) }
        let start = try cpuMilliseconds()
        try await watcher.start(folder)
        let activated = try cpuMilliseconds()
        try await Task.sleep(for: .seconds(seconds))
        let end = try cpuMilliseconds()
        if let issue { throw RuleError(issue) }
        guard delivered == 0 else { throw RuleError("Delivered a protected file") }
        print(String(format: "activation %.2f ms | next %d s %.2f ms | follow-up inspections %d",
                     activated - start, seconds, end - activated, inspections))
        if !offsets.isEmpty { print("First inspections since start: \(offsets)") }
    }
}
