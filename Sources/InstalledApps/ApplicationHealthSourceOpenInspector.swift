import Darwin
import Foundation

/// One bounded check of an explicitly reviewed Trash source. A directory
/// scan runs from its pinned descriptor; lsof does not follow nested
/// symbolic links or mounted subdirectories without additional flags. A
/// regular file uses its pinned Trash parent and one exact relative leaf.
package enum ApplicationHealthSourceOpenInspector {
    package static func inspect(source: URL, identity: ApplicationDataIdentity, trashRoot: URL,
                                trashRootIdentity: ApplicationDataIdentity) async throws -> ApplicationOpenFileEvidence {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .utility) {
            try inspectPinned(source: source, identity: identity, trashRoot: trashRoot, trashRootIdentity: trashRootIdentity)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
    }

    private static func inspectPinned(source: URL, identity: ApplicationDataIdentity, trashRoot: URL,
                                      trashRootIdentity: ApplicationDataIdentity) throws -> ApplicationOpenFileEvidence {
        try Task.checkCancellation()
        guard validSource(source, identity: identity, trashRoot: trashRoot, trashRootIdentity: trashRootIdentity) else {
            return .init(paths: [], status: .unavailable)
        }
        let workingDirectory = identity.isDirectory ? source : trashRoot
        let directoryIdentity = identity.isDirectory ? identity : trashRootIdentity
        var pin: DirectoryPin?
        do {
            pin = try DirectoryPin(workingDirectory)
            try pin?.verifyDirectory(directoryIdentity)
        } catch { return .init(paths: [], status: .unavailable) }
        guard let fd = pin?.fd, let output = tmpfile() else { return .init(paths: [], status: .unavailable) }
        defer { fclose(output) }
        guard let errors = tmpfile() else { return .init(paths: [], status: .unavailable) }
        defer { fclose(errors) }
        let arguments = ["-nP", "-F0pRcgfn"] + (identity.isDirectory ? ["+D", "."] : ["--", source.lastPathComponent])
        guard validSource(source, identity: identity, trashRoot: trashRoot, trashRootIdentity: trashRootIdentity),
              let child = launch(arguments, workingDirectory: fd, output: fileno(output), errors: fileno(errors)) else {
            return .init(paths: [], status: .unavailable)
        }
        // The child cwd holds the pinned directory. Release our own pin
        // before lsof observes open descriptors.
        pin = nil
        guard let exit = try waitForExit(child) else { return .init(paths: [], status: .unavailable) }
        try Task.checkCancellation()
        do {
            let outputLimit = 1_048_576
            let errorLimit = 65_536
            let records = FileHandle(fileDescriptor: fileno(output), closeOnDealloc: false)
            let diagnostics = FileHandle(fileDescriptor: fileno(errors), closeOnDealloc: false)
            try records.seek(toOffset: 0)
            try diagnostics.seek(toOffset: 0)
            let data = try records.read(upToCount: outputLimit + 1) ?? Data()
            let messages = try diagnostics.read(upToCount: errorLimit + 1) ?? Data()
            guard data.count <= outputLimit, messages.count <= errorLimit,
                  validSource(source, identity: identity, trashRoot: trashRoot, trashRootIdentity: trashRootIdentity) else {
                return .init(paths: [], status: .partial)
            }
            let result = openPaths(data, diagnosticPID: child, workingDirectory: workingDirectory, source: source, directory: identity.isDirectory)
            // A normal no-match can exit 1. The pinned cwd also produces
            // records for lsof and its own identified helper. No external
            // records, parse gaps or warnings may exist for a complete no-match.
            if !result.incomplete, result.paths.isEmpty, messages.isEmpty, exit == 0 || exit == 1 {
                return .init(paths: [], status: .complete)
            }
            return .init(paths: result.paths,
                         status: exit == 0 && messages.isEmpty && !result.incomplete ? .complete : .partial)
        } catch { return .init(paths: [], status: .unavailable) }
    }

    private static func launch(_ arguments: [String], workingDirectory: Int32, output: Int32, errors: Int32) -> pid_t? {
        let null = open("/dev/null", O_RDONLY | O_CLOEXEC)
        guard null >= 0 else { return nil }
        defer { close(null) }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawn_file_actions_addfchdir_np(&actions, workingDirectory) == 0,
              posix_spawn_file_actions_adddup2(&actions, null, STDIN_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, errors, STDERR_FILENO) == 0 else { return nil }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)) == 0 else { return nil }
        let executable = "/usr/sbin/lsof"
        var argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let environmentStrings: [String] = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LANG=C", "LC_ALL=C"]
        var environment = environmentStrings.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) }; environment.forEach { free($0) } }
        guard argv.dropLast().allSatisfy({ $0 != nil }), environment.dropLast().allSatisfy({ $0 != nil }) else { return nil }
        var pid: pid_t = 0
        guard posix_spawn(&pid, executable, &actions, &attributes, &argv, &environment) == 0, pid > 0 else { return nil }
        return pid
    }

    private static func waitForExit(_ child: pid_t) throws -> Int32? {
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        var status: Int32 = 0
        while true {
            let observed = waitpid(child, &status, WNOHANG)
            if observed == child { return status & 0x7f == 0 ? (status >> 8) & 0xff : nil }
            if observed < 0, errno != EINTR { return nil }
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline {
                // Terminate our diagnostic process group on timeout. No
                // application being inspected is signaled.
                kill(-child, SIGKILL)
                while waitpid(child, &status, 0) < 0, errno == EINTR {}
                try Task.checkCancellation()
                return nil
            }
            usleep(25_000)
        }
    }

    private static func validSource(_ source: URL, identity: ApplicationDataIdentity, trashRoot: URL,
                                    trashRootIdentity: ApplicationDataIdentity) -> Bool {
        guard let root = ApplicationDataIdentity.physicalComponents(of: trashRoot),
              let item = ApplicationDataIdentity.physicalComponents(of: source), item.starts(with: root),
              item.count == root.count + 1, root.contains(where: { [".trash", ".trashes"].contains($0.lowercased()) }),
              let current = ApplicationDataIdentity.read(at: trashRoot), current.matchesDirectoryLocation(trashRootIdentity),
              current.owner == geteuid(), identity.owner == geteuid(), identity.parent == current.file,
              ApplicationDataIdentity.read(at: source) == identity else { return false }
        return true
    }

    private struct ProcessRecord {
        let pid: Int32
        var parent: Int32? = nil
        var group: Int32? = nil
        var command: String? = nil
        var names: [String] = []
    }

    private static func openPaths(_ data: Data, diagnosticPID: pid_t, workingDirectory: URL, source: URL,
                                  directory: Bool) -> (paths: Set<URL>, incomplete: Bool) {
        guard let root = ApplicationDataIdentity.physicalComponents(of: source) else { return ([], true) }
        var processes: [ProcessRecord] = []
        var current: ProcessRecord?
        var incomplete = false
        for bytes in data.split(separator: 0) {
            guard let field = String(data: bytes, encoding: .utf8) else { incomplete = true; continue }
            let value = field.drop(while: { $0 == "\n" })
            guard let tag = value.first else { continue }
            let payload = String(value.dropFirst())
            switch tag {
            case "p":
                if let current { processes.append(current) }
                if let pid = Int32(payload), pid > 0 { current = ProcessRecord(pid: pid) }
                else { current = nil; incomplete = true }
            case "R": current?.parent = Int32(payload)
            case "g": current?.group = Int32(payload)
            case "c": current?.command = payload
            case "n":
                if current == nil { incomplete = true }
                else { current?.names.append(payload) }
            default: break
            }
        }
        if let current { processes.append(current) }
        if !data.isEmpty && processes.isEmpty { incomplete = true }
        var result = Set<URL>()
        for process in processes {
            // The helper inherits lsof's pinned cwd. Exclude only the
            // launched process group and actual spawned PID/child identity.
            if process.group == diagnosticPID, process.command == "lsof",
               process.pid == diagnosticPID || process.parent == diagnosticPID { continue }
            if process.names.isEmpty { incomplete = true }
            for name in process.names {
                guard let path = nameURL(name, workingDirectory: workingDirectory),
                      let components = ApplicationDataIdentity.physicalComponents(of: path),
                      directory ? components.starts(with: root) : components == root else {
                    incomplete = true
                    continue
                }
                result.insert(path)
            }
        }
        return (result, incomplete)
    }

    private static func nameURL(_ name: String, workingDirectory: URL) -> URL? {
        if name.hasPrefix("/") { return URL(fileURLWithPath: name) }
        if name == "." { return workingDirectory }
        var components = name.split(separator: "/").map(String.init)
        if components.first == "." { components.removeFirst() }
        guard !components.isEmpty, components.allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
        return components.reduce(workingDirectory) { $0.appendingPathComponent($1) }
    }
}
