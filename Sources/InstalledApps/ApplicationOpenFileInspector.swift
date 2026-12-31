import Darwin
import FileSafety
import Foundation

package struct ApplicationOpenFileEvidence: Sendable {
    package enum Status: Equatable, Sendable {
        case complete
        case partial
        case unavailable
    }

    package let paths: Set<URL>
    package let status: Status

    package init(paths: Set<URL>, status: Status) {
        self.paths = paths
        self.status = status
    }
}

/// Supplemental evidence for explicitly requested diagnostics, restricted to
/// related process IDs and authorized paths. Missing evidence never establishes
/// that application data is safe to move. No privileged or continuous scan.
package enum ApplicationOpenFileInspector {
    package static func inspect(processIDs: Set<Int32>, authorizedRoots: [URL]) async throws -> ApplicationOpenFileEvidence {
        try Task.checkCancellation()
        let roots = authorizedRoots.filter { $0.isFileURL && $0.path.hasPrefix("/") && $0.path != "/" }.map(\.path)
        let valid = processIDs.filter { $0 > 0 }.sorted()
        guard !valid.isEmpty, !roots.isEmpty else {
            return ApplicationOpenFileEvidence(paths: [], status: .unavailable)
        }
        let selected = Set(valid.prefix(64))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-a", "-p", selected.sorted().map(String.init).joined(separator: ","), "-F0pn"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // Use an anonymous file rather than waiting on a potentially full pipe.
        guard let file = tmpfile() else { return ApplicationOpenFileEvidence(paths: [], status: .unavailable) }
        defer { fclose(file) }
        let output = FileHandle(fileDescriptor: fileno(file), closeOnDealloc: false)
        process.standardOutput = output
        let (exits, completion) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { child in
            completion.yield(child.terminationStatus)
            completion.finish()
        }
        do { try process.run() }
        catch { return ApplicationOpenFileEvidence(paths: [], status: .unavailable) }
        let timeout = Task {
            try await Task.sleep(for: .seconds(4))
            completion.finish()
        }
        defer { timeout.cancel() }
        guard let exit = await exits.first(where: { _ in true }) else {
            if process.isRunning { process.terminate() }
            try Task.checkCancellation()
            return ApplicationOpenFileEvidence(paths: [], status: .unavailable)
        }
        try Task.checkCancellation()
        let limit = 1_048_576
        do {
            try output.seek(toOffset: 0)
            let data = try output.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { return ApplicationOpenFileEvidence(paths: [], status: .partial) }
            let result = parse(data, processIDs: selected, authorizedRoots: roots)
            let complete = exit == 0 && result.seen == selected && selected.count == processIDs.count
            return ApplicationOpenFileEvidence(paths: result.paths, status: complete ? .complete : .partial)
        } catch {
            return ApplicationOpenFileEvidence(paths: [], status: .unavailable)
        }
    }

    static func parse(_ data: Data, processIDs: Set<Int32>, authorizedRoots: [String]) -> (paths: Set<URL>, seen: Set<Int32>) {
        var paths = Set<URL>()
        var seen = Set<Int32>()
        var current: Int32?
        // lsof's NUL-delimited output preserves spaces and embedded newlines in
        // names; record separators alone can precede a field.
        for bytes in data.split(separator: 0) {
            guard let field = String(data: bytes, encoding: .utf8) else { continue }
            let value = field.drop(while: { $0 == "\n" })
            guard let tag = value.first else { continue }
            let content = String(value.dropFirst())
            if tag == "p" {
                current = Int32(content)
                if let current, processIDs.contains(current) { seen.insert(current) }
            } else if tag == "n", let current, processIDs.contains(current), content.hasPrefix("/"),
                      !content.utf8.contains(0),
                      ApplicationPathProtection.userProtectionReason(for: content, userProtectedDirectories: authorizedRoots) != nil {
                paths.insert(URL(fileURLWithPath: content))
            }
        }
        return (paths, seen)
    }
}
