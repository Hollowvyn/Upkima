import Darwin
import Foundation

package enum ComponentReceiptStatus: Equatable, Sendable {
    case unclaimed, claimed, unavailable
}

/// Read-only ownership evidence for an explicitly selected standalone
/// component. Never enumerate package receipts or run an uninstall command.
package enum ComponentPackageReceiptInspector {
    package static func check(_ paths: [URL]) async throws -> ComponentReceiptStatus {
        guard !paths.isEmpty else { return .unavailable }
        for path in paths {
            try Task.checkCancellation()
            let result = try await receipt(at: path)
            if result != .unclaimed { return result }
        }
        return .unclaimed
    }

    private static func receipt(at path: URL) async throws -> ComponentReceiptStatus {
        // A restoration also checks the now-vacant original addresses for
        // newly claimed package receipts. The caller verifies their scope.
        guard let path = canonicalMetadataURL(path), let outputFile = tmpfile() else { return .unavailable }
        defer { fclose(outputFile) }
        let output = FileHandle(fileDescriptor: fileno(outputFile), closeOnDealloc: false)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/pkgutil")
        process.arguments = ["--file-info-plist", path.path]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = output
        let (exits, completion) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { child in
            completion.yield(child.terminationStatus)
            completion.finish()
        }
        do { try process.run() }
        catch { return .unavailable }
        let timer = Task {
            try await Task.sleep(for: .seconds(5))
            completion.finish()
        }
        defer { timer.cancel() }
        guard let status = await exits.first(where: { _ in true }) else {
            if process.isRunning { process.terminate() }
            try Task.checkCancellation()
            return .unavailable
        }
        try Task.checkCancellation()
        guard status == 0 else { return .unavailable }
        do {
            try output.seek(toOffset: 0)
            let limit = 1_048_576
            let data = try output.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { return .unavailable }
            return parse(data, expected: path)
        } catch {
            return .unavailable
        }
    }

    static func parse(_ data: Data, expected: URL) -> ComponentReceiptStatus {
        guard let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let reported = values["path"] as? String, reported.hasPrefix("/"),
              URL(fileURLWithPath: reported).resolvingSymlinksInPath().path == expected.resolvingSymlinksInPath().path,
              let entries = values["path-info"] as? [Any] else { return .unavailable }
        // Any recorded package association is protective evidence; do not
        // infer ownership grants or remove receipts.
        return entries.isEmpty ? .unclaimed : .claimed
    }
}
