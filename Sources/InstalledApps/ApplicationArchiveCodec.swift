import CryptoKit
import Darwin
import Foundation

package struct ApplicationArchiveIntegrity: Codable, Equatable, Sendable {
    package let archiveSHA256: String
    package let archiveBytes: Int64
    package let bundleName: String
    package let bundleFingerprint: ApplicationBundleFingerprint
    package let quarantineAttributes: [ArchiveQuarantineAttribute]

    package init(archiveSHA256: String, archiveBytes: Int64, bundleName: String,
                 bundleFingerprint: ApplicationBundleFingerprint, quarantineAttributes: [ArchiveQuarantineAttribute] = []) {
        self.archiveSHA256 = archiveSHA256
        self.archiveBytes = archiveBytes
        self.bundleName = bundleName
        self.bundleFingerprint = bundleFingerprint
        self.quarantineAttributes = quarantineAttributes
    }
}

package struct StagedApplicationArchive: Codable, Equatable, Sendable {
    package let url: URL
    package let identity: ApplicationDataIdentity
    package let integrity: ApplicationArchiveIntegrity
    package let sourceURL: URL
    package let sourceIdentity: ApplicationDataIdentity

    package init(url: URL, identity: ApplicationDataIdentity, integrity: ApplicationArchiveIntegrity,
                 sourceURL: URL, sourceIdentity: ApplicationDataIdentity) {
        self.url = url
        self.identity = identity
        self.integrity = integrity
        self.sourceURL = sourceURL
        self.sourceIdentity = sourceIdentity
    }
}

package struct ExtractedApplicationArchive: Codable, Equatable, Sendable {
    package let url: URL
    package let identity: ApplicationDataIdentity
    package let integrity: ApplicationArchiveIntegrity

    package init(url: URL, identity: ApplicationDataIdentity, integrity: ApplicationArchiveIntegrity) {
        self.url = url
        self.identity = identity
        self.integrity = integrity
    }
}

/// Creates and verifies an archive entirely inside an exact, newly allocated
/// owner-only workspace. A separate reviewed operation publishes or restores
/// the resulting artifact. This codec never overwrites an existing path.
package struct ApplicationArchiveCodec: Sendable {
    private let limits: ApplicationArchiveLimits
    private let processTimeout: TimeInterval

    package init(entryLimit: Int = 250_000, byteLimit: Int64 = 128 * 1_024 * 1_024 * 1_024,
                 processTimeout: TimeInterval = 1_800) {
        limits = ApplicationArchiveLimits(entries: max(1, min(entryLimit, 250_000)),
            bytes: max(1, min(byteLimit, 128 * 1_024 * 1_024 * 1_024)))
        self.processTimeout = max(0.1, min(processTimeout, 1_800))
    }

    package func fingerprint(bundle: URL, identity: ApplicationDataIdentity) async throws -> ApplicationBundleFingerprint {
        try await background { try inspect(bundle: bundle, identity: identity).fingerprint }
    }

    package func create(source: URL, identity: ApplicationDataIdentity, workspace: URL,
                        workspaceIdentity: ApplicationDataIdentity) async throws -> StagedApplicationArchive {
        try await background { try createArchive(source: source, identity: identity, workspace: workspace, expected: workspaceIdentity) }
    }

    /// Verify exact bytes for history or preview without unpacking anything.
    package func verifyArchiveFile(archive: URL, identity: ApplicationDataIdentity,
                                   integrity: ApplicationArchiveIntegrity) async throws {
        try await background {
            try validate(integrity)
            let fd = try ArchiveFilesystem.openPinned(archive, expecting: identity, directory: false)
            defer { close(fd) }
            try checkArchive(fd, url: archive, expected: identity, integrity: integrity)
        }
    }

    /// Full roundtrip integrity check in an empty private workspace. No loose
    /// application or temporary archive remains on successful verification.
    package func verify(archive: URL, identity: ApplicationDataIdentity, integrity: ApplicationArchiveIntegrity,
                        workspace: URL, workspaceIdentity: ApplicationDataIdentity) async throws {
        try await background {
            _ = try unpackArchive(archive: archive, identity: identity, integrity: integrity,
                                  workspace: workspace, expected: workspaceIdentity, keepBundle: false)
        }
    }

    package func extract(archive: URL, identity: ApplicationDataIdentity, integrity: ApplicationArchiveIntegrity,
                         workspace: URL, workspaceIdentity: ApplicationDataIdentity) async throws -> ExtractedApplicationArchive {
        try await background {
            guard let extracted = try unpackArchive(archive: archive, identity: identity, integrity: integrity,
                                                     workspace: workspace, expected: workspaceIdentity, keepBundle: true) else {
                throw ApplicationArchiveError.integrityMismatch
            }
            return extracted
        }
    }

    private func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .utility) { try work() }
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: { worker.cancel() }
    }

    private func inspect(bundle: URL, identity: ApplicationDataIdentity) throws -> ArchiveTreeResult {
        var tree = ApplicationArchiveTree(limits: limits)
        return try tree.inspect(bundle: bundle, identity: identity)
    }

    private func createArchive(source: URL, identity: ApplicationDataIdentity, workspace: URL,
                               expected: ApplicationDataIdentity) throws -> StagedApplicationArchive {
        let name = source.lastPathComponent
        guard validBundleName(name), identity.isDirectory,
              let metadata = ApplicationBundleMetadata(at: source), metadata.identity == identity.file,
              metadata.metadataComplete, metadata.hasExecutable else { throw ApplicationArchiveError.invalidSource }
        let workspaceFD = try openWorkspace(workspace, expected)
        defer { close(workspaceFD) }
        let sourceContainer = workspace.appendingPathComponent("source", isDirectory: true)
        let sourceFD = try ArchiveFilesystem.makeDirectory(workspaceFD, "source")
        defer { close(sourceFD) }
        let sourceContainerIdentity = try directoryIdentity(sourceFD)
        let privateBundle = try ArchiveFilesystem.makeDirectory(sourceFD, name)
        defer { close(privateBundle) }
        var tree = ApplicationArchiveTree(limits: limits)
        let original = try tree.inspect(bundle: source, identity: identity, destination: privateBundle)
        try requireWorkspace(workspace, expected)
        guard ApplicationDataIdentity.read(at: sourceContainer)?.file == sourceContainerIdentity,
              try ArchiveFilesystem.entries(sourceFD, limit: 1).map(\.name) == [name] else {
            throw ApplicationArchiveError.workspaceChanged
        }
        let archiveURL = workspace.appendingPathComponent("archive.zip")
        let archiveFD = try createFile(workspaceFD, "archive.zip")
        defer { close(archiveFD) }
        // Archive the private container's one child. Archiving the app as the
        // --keepParent argument itself drops its root directory AppleDouble
        // metadata in ditto. This produces one .app root with its attributes.
        try runDitto(["-c", "-k", "--sequesterRsrc", "-X", "--rsrc", "--extattr", "--acl", "--qtn",
                      ".", "-"], workingDirectory: sourceFD, output: archiveFD)
        guard fsync(archiveFD) == 0, let archiveIdentity = ApplicationDataIdentity.read(at: archiveURL),
              !archiveIdentity.isDirectory, archiveIdentity.size > 0, archiveIdentity.size <= limits.archiveBytes,
              try fileIdentity(archiveFD) == archiveIdentity.file else { throw ApplicationArchiveError.ioFailure }
        let hash = try digestArchive(archiveFD, bytes: archiveIdentity.size)
        let integrity = ApplicationArchiveIntegrity(archiveSHA256: hash, archiveBytes: archiveIdentity.size,
            bundleName: name, bundleFingerprint: original.fingerprint, quarantineAttributes: original.quarantine)
        try validate(integrity)
        try requireWorkspace(workspace, expected)
        let verificationFD = try ArchiveFilesystem.makeDirectory(workspaceFD, "verification")
        defer { close(verificationFD) }
        let verificationIdentity = try directoryIdentity(verificationFD)
        let verificationURL = workspace.appendingPathComponent("verification", isDirectory: true)
        _ = try decode(archiveFD, into: verificationURL, destination: verificationFD, integrity: integrity)
        guard ApplicationDataIdentity.read(at: archiveURL) == archiveIdentity,
              try inspect(bundle: source, identity: identity).fingerprint == original.fingerprint else {
            throw ApplicationArchiveError.changedSource
        }
        try requireWorkspace(workspace, expected)
        try removePrivateDirectory(workspaceFD, "source", identity: sourceContainerIdentity)
        try removePrivateDirectory(workspaceFD, "verification", identity: verificationIdentity)
        guard try ArchiveFilesystem.entries(workspaceFD, limit: 1).map(\.name) == ["archive.zip"],
              ApplicationDataIdentity.read(at: archiveURL) == archiveIdentity else { throw ApplicationArchiveError.workspaceChanged }
        return StagedApplicationArchive(url: archiveURL, identity: archiveIdentity, integrity: integrity,
                                        sourceURL: source, sourceIdentity: identity)
    }

    private func unpackArchive(archive: URL, identity: ApplicationDataIdentity, integrity: ApplicationArchiveIntegrity,
                               workspace: URL, expected: ApplicationDataIdentity,
                               keepBundle: Bool) throws -> ExtractedApplicationArchive? {
        try validate(integrity)
        let workspaceFD = try openWorkspace(workspace, expected)
        defer { close(workspaceFD) }
        let original = try ArchiveFilesystem.openPinned(archive, expecting: identity, directory: false)
        defer { close(original) }
        let inputFD = try createFile(workspaceFD, "input.zip")
        defer { close(inputFD) }
        let inputIdentity = try fileIdentity(inputFD)
        // Hash the same streamed bytes saved to the private input. Never
        // extract from a publicly movable or concurrently modified archive.
        guard identity.size == integrity.archiveBytes,
              try digestArchive(original, bytes: integrity.archiveBytes, copyTo: inputFD) == integrity.archiveSHA256,
              ApplicationDataIdentity.read(at: archive) == identity, fsync(inputFD) == 0 else {
            throw ApplicationArchiveError.integrityMismatch
        }
        try requireWorkspace(workspace, expected)
        let extractionFD = try ArchiveFilesystem.makeDirectory(workspaceFD, "extraction")
        defer { close(extractionFD) }
        let extractionIdentity = try directoryIdentity(extractionFD)
        let extractionURL = workspace.appendingPathComponent("extraction", isDirectory: true)
        let decoded = try decode(inputFD, into: extractionURL, destination: extractionFD, integrity: integrity)
        try requireWorkspace(workspace, expected)
        if keepBundle {
            guard renameatx_np(extractionFD, integrity.bundleName, workspaceFD, integrity.bundleName, UInt32(RENAME_EXCL)) == 0 else {
                throw ApplicationArchiveError.workspaceChanged
            }
        }
        try removePrivateDirectory(workspaceFD, "extraction", identity: extractionIdentity)
        try removePrivateFile(workspaceFD, "input.zip", identity: inputIdentity)
        try requireWorkspace(workspace, expected)
        if keepBundle {
            let restored = workspace.appendingPathComponent(integrity.bundleName, isDirectory: true)
            guard try ArchiveFilesystem.entries(workspaceFD, limit: 1).map(\.name) == [integrity.bundleName],
                  let stamp = ApplicationDataIdentity.read(at: restored), stamp.file == decoded.identity.file,
                  stamp.isDirectory else { throw ApplicationArchiveError.workspaceChanged }
            return ExtractedApplicationArchive(url: restored, identity: stamp, integrity: integrity)
        }
        guard try ArchiveFilesystem.entries(workspaceFD, limit: 0).isEmpty else { throw ApplicationArchiveError.workspaceChanged }
        return nil
    }

    /// Only a ZIP made by this codec or byte-for-byte verified against a
    /// durable successful codec receipt is accepted for extraction. The tool
    /// reads a pinned regular archive and writes into an empty private folder.
    private func decode(_ archive: Int32, into directory: URL, destination: Int32,
                        integrity: ApplicationArchiveIntegrity) throws -> ExtractedApplicationArchive {
        guard lseek(archive, 0, SEEK_SET) == 0, try ArchiveFilesystem.entries(destination, limit: 0).isEmpty,
              ApplicationDataIdentity.read(at: directory)?.file == (try directoryIdentity(destination)) else {
            throw ApplicationArchiveError.workspaceChanged
        }
        try runDitto(["-x", "-k", "--rsrc", "--extattr", "--acl", "--qtn", "-", "."],
                     workingDirectory: destination, input: archive)
        guard try ArchiveFilesystem.entries(destination, limit: 1).map(\.name) == [integrity.bundleName] else {
            throw ApplicationArchiveError.integrityMismatch
        }
        let bundle = directory.appendingPathComponent(integrity.bundleName, isDirectory: true)
        guard let initial = ApplicationDataIdentity.read(at: bundle), initial.isDirectory else { throw ApplicationArchiveError.integrityMismatch }
        let bundleFD = try ArchiveFilesystem.openPinned(bundle, expecting: initial, directory: true)
        defer { close(bundleFD) }
        try restoreQuarantine(bundleFD, attributes: integrity.quarantineAttributes, device: initial.file.device)
        guard let stamp = ApplicationDataIdentity.read(at: bundle), stamp.file == initial.file,
              let metadata = ApplicationBundleMetadata(at: bundle), metadata.metadataComplete, metadata.hasExecutable,
              try inspect(bundle: bundle, identity: stamp).fingerprint == integrity.bundleFingerprint else {
            throw ApplicationArchiveError.integrityMismatch
        }
        return ExtractedApplicationArchive(url: bundle, identity: stamp, integrity: integrity)
    }

    private func restoreQuarantine(_ root: Int32, attributes: [ArchiveQuarantineAttribute], device: Int32) throws {
        for attribute in attributes {
            try Task.checkCancellation()
            var fd = dup(root)
            guard fd >= 0 else { throw ApplicationArchiveError.ioFailure }
            defer { close(fd) }
            for (index, component) in attribute.pathComponents.enumerated() {
                let last = index == attribute.pathComponents.count - 1
                var metadata = stat()
                guard fstatat(fd, component, &metadata, AT_SYMLINK_NOFOLLOW) == 0,
                      metadata.st_dev == device, metadata.st_mode & S_IFMT == S_IFDIR ||
                          last && metadata.st_mode & S_IFMT == S_IFREG else { throw ApplicationArchiveError.integrityMismatch }
                let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (metadata.st_mode & S_IFMT == S_IFDIR ? O_DIRECTORY : O_NONBLOCK)
                let next = openat(fd, component, flags)
                guard next >= 0 else { throw ApplicationArchiveError.integrityMismatch }
                close(fd)
                fd = next
                var opened = stat()
                guard fstat(fd, &opened) == 0, ArchiveFilesystem.unchanged(metadata, opened) else {
                    throw ApplicationArchiveError.integrityMismatch
                }
            }
            try setQuarantine(attribute.value, on: fd)
        }
    }

    private func setQuarantine(_ value: Data, on fd: Int32) throws {
        let result = value.withUnsafeBytes { fsetxattr(fd, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0) }
        if result == 0 { return }
        // Some signed bundles contain read-only quarantined resources. Only
        // within the exact private extraction, temporarily permit the owner
        // to restore this attribute, then reinstate the original mode. The
        // full tree fingerprint also checks the final ACL and permissions.
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_uid == geteuid(), metadata.st_mode & S_IWUSR == 0 else {
            throw ApplicationArchiveError.metadataUnavailable
        }
        let original = mode_t(metadata.st_mode & 0o7777)
        guard fchmod(fd, original | S_IWUSR) == 0 else { throw ApplicationArchiveError.metadataUnavailable }
        let updated = value.withUnsafeBytes { fsetxattr(fd, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0) }
        let restored = fchmod(fd, original)
        guard updated == 0, restored == 0 else { throw ApplicationArchiveError.metadataUnavailable }
    }

    private func checkArchive(_ fd: Int32, url: URL, expected: ApplicationDataIdentity,
                              integrity: ApplicationArchiveIntegrity) throws {
        guard expected.size == integrity.archiveBytes, try digestArchive(fd, bytes: integrity.archiveBytes) == integrity.archiveSHA256,
              ApplicationDataIdentity.read(at: url) == expected else { throw ApplicationArchiveError.integrityMismatch }
    }

    private func digestArchive(_ fd: Int32, bytes: Int64, copyTo: Int32? = nil) throws -> String {
        guard bytes > 0, bytes <= limits.archiveBytes, lseek(fd, 0, SEEK_SET) == 0 else { throw ApplicationArchiveError.limitExceeded }
        var result = SHA256()
        var total: Int64 = 0
        var buffer = Data(count: limits.chunk)
        while true {
            try Task.checkCancellation()
            let length = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if length < 0 && errno == EINTR { continue }
            guard length >= 0 else { throw ApplicationArchiveError.ioFailure }
            if length == 0 { break }
            total += Int64(length)
            guard total <= bytes else { throw ApplicationArchiveError.integrityMismatch }
            try buffer.withUnsafeBytes { raw in
                let part = UnsafeRawBufferPointer(rebasing: raw.prefix(length))
                result.update(bufferPointer: part)
                if let copyTo { try ArchiveFilesystem.writeAll(copyTo, buffer: part) }
            }
        }
        guard total == bytes else { throw ApplicationArchiveError.integrityMismatch }
        return ArchiveFilesystem.hex(result.finalize())
    }

    private func validate(_ integrity: ApplicationArchiveIntegrity) throws {
        let fingerprint = integrity.bundleFingerprint
        guard validBundleName(integrity.bundleName), validDigest(integrity.archiveSHA256), validDigest(fingerprint.digest),
              integrity.archiveBytes > 0, integrity.archiveBytes <= limits.archiveBytes,
              fingerprint.schema == 1, fingerprint.entryCount > 0, fingerprint.entryCount <= limits.entries,
              fingerprint.regularBytes >= 0, fingerprint.regularBytes <= limits.bytes,
              fingerprint.attributeBytes >= 0, fingerprint.attributeBytes <= limits.attributes,
              integrity.quarantineAttributes.count <= fingerprint.entryCount else { throw ApplicationArchiveError.integrityMismatch }
        var quarantineBytes = 0
        var paths = Set<[String]>()
        for attribute in integrity.quarantineAttributes {
            guard attribute.pathComponents.count <= limits.depth,
                  attribute.pathComponents.allSatisfy(ArchiveFilesystem.safeName),
                  paths.insert(attribute.pathComponents).inserted else { throw ApplicationArchiveError.integrityMismatch }
            let pathBytes = attribute.pathComponents.joined(separator: "/").utf8.count
            guard pathBytes <= 4_096, attribute.value.count <= limits.quarantine - quarantineBytes else {
                throw ApplicationArchiveError.limitExceeded
            }
            quarantineBytes += attribute.value.count + pathBytes
            guard quarantineBytes <= limits.quarantine else { throw ApplicationArchiveError.limitExceeded }
        }
    }

    private func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private func validBundleName(_ value: String) -> Bool {
        ArchiveFilesystem.safeName(value) && value.lowercased().hasSuffix(".app") && value.count > 4
    }

    private func openWorkspace(_ url: URL, _ expected: ApplicationDataIdentity) throws -> Int32 {
        guard expected.isDirectory, expected.owner == geteuid(), expected.mode & 0o777 == 0o700 else {
            throw ApplicationArchiveError.workspaceChanged
        }
        let fd = try ArchiveFilesystem.openPinned(url, expecting: expected, directory: true)
        do {
            guard try ArchiveFilesystem.entries(fd, limit: 0).isEmpty else { throw ApplicationArchiveError.workspaceChanged }
            return fd
        } catch { close(fd); throw error }
    }

    private func requireWorkspace(_ url: URL, _ expected: ApplicationDataIdentity) throws {
        guard let current = ApplicationDataIdentity.read(at: url), expected.matchesDirectoryLocation(current) else {
            throw ApplicationArchiveError.workspaceChanged
        }
    }

    private func createFile(_ parent: Int32, _ name: String) throws -> Int32 {
        let fd = openat(parent, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ApplicationArchiveError.workspaceChanged }
        return fd
    }

    private func fileIdentity(_ fd: Int32) throws -> ApplicationFileIdentity {
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else { throw ApplicationArchiveError.ioFailure }
        return ApplicationFileIdentity(metadata: metadata)
    }

    private func directoryIdentity(_ fd: Int32) throws -> ApplicationFileIdentity {
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR else { throw ApplicationArchiveError.ioFailure }
        return ApplicationFileIdentity(metadata: metadata)
    }

    /// Recursively remove only a private directory this operation created,
    /// pinned by identity; never follow symlinks or cross a mounted filesystem.
    /// A failed verification leaves the staging area for journal recovery.
    private func removePrivateDirectory(_ parent: Int32, _ name: String, identity: ApplicationFileIdentity) throws {
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ApplicationArchiveError.workspaceChanged }
        defer { close(fd) }
        guard try directoryIdentity(fd) == identity else { throw ApplicationArchiveError.workspaceChanged }
        var remaining = limits.entries + 4
        try removeContents(fd, device: identity.device, remaining: &remaining)
        var current = stat()
        guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              ApplicationFileIdentity(metadata: current) == identity, unlinkat(parent, name, AT_REMOVEDIR) == 0 else {
            throw ApplicationArchiveError.workspaceChanged
        }
    }

    private func removeContents(_ fd: Int32, device: Int32, remaining: inout Int) throws {
        try Task.checkCancellation()
        var directory = stat()
        guard fstat(fd, &directory) == 0, directory.st_dev == device, directory.st_uid == geteuid(),
              fchmod(fd, mode_t(directory.st_mode & 0o7777) | 0o700) == 0 else { throw ApplicationArchiveError.workspaceChanged }
        for entry in try ArchiveFilesystem.entries(fd, limit: remaining) {
            remaining -= 1
            guard remaining >= 0 else { throw ApplicationArchiveError.limitExceeded }
            var item = stat()
            guard fstatat(fd, entry.name, &item, AT_SYMLINK_NOFOLLOW) == 0, item.st_dev == device,
                  item.st_ino == entry.inode else { throw ApplicationArchiveError.workspaceChanged }
            let identity = ApplicationFileIdentity(metadata: item)
            let isDirectory = item.st_mode & S_IFMT == S_IFDIR
            if isDirectory {
                let child = openat(fd, entry.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw ApplicationArchiveError.workspaceChanged }
                defer { close(child) }
                guard try directoryIdentity(child) == identity else { throw ApplicationArchiveError.workspaceChanged }
                try removeContents(child, device: device, remaining: &remaining)
            }
            var current = stat()
            guard fstatat(fd, entry.name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  ApplicationFileIdentity(metadata: current) == identity,
                  unlinkat(fd, entry.name, isDirectory ? AT_REMOVEDIR : 0) == 0 else {
                throw ApplicationArchiveError.workspaceChanged
            }
        }
    }

    private func removePrivateFile(_ parent: Int32, _ name: String, identity: ApplicationFileIdentity) throws {
        var current = stat()
        guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0, current.st_mode & S_IFMT == S_IFREG,
              ApplicationFileIdentity(metadata: current) == identity, unlinkat(parent, name, 0) == 0 else {
            throw ApplicationArchiveError.workspaceChanged
        }
    }

    private func runDitto(_ arguments: [String], workingDirectory: Int32, input: Int32? = nil, output: Int32? = nil) throws {
        try Task.checkCancellation()
        let null = open("/dev/null", O_RDWR | O_CLOEXEC)
        guard null >= 0 else { throw ApplicationArchiveError.ioFailure }
        defer { close(null) }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw ApplicationArchiveError.archiveFailed }
        defer { posix_spawn_file_actions_destroy(&actions) }
        // The child works from the actual pinned directory descriptor. No
        // absolute staging path can be redirected between review and launch.
        guard posix_spawn_file_actions_addfchdir_np(&actions, workingDirectory) == 0,
              posix_spawn_file_actions_adddup2(&actions, input ?? null, STDIN_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, output ?? null, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, null, STDERR_FILENO) == 0 else {
            throw ApplicationArchiveError.archiveFailed
        }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw ApplicationArchiveError.archiveFailed }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else {
            throw ApplicationArchiveError.archiveFailed
        }
        let executable = "/usr/bin/ditto"
        var argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let variables: [String] = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LANG=C", "LC_ALL=C"]
        var environment = variables.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) }; environment.forEach { free($0) } }
        guard argv.dropLast().allSatisfy({ $0 != nil }), environment.dropLast().allSatisfy({ $0 != nil }) else {
            throw ApplicationArchiveError.ioFailure
        }
        var pid: pid_t = 0
        let started = ProcessInfo.processInfo.systemUptime
        guard posix_spawn(&pid, executable, &actions, &attributes, &argv, &environment) == 0 else {
            throw ApplicationArchiveError.archiveFailed
        }
        var status: Int32 = 0
        while true {
            let observed = waitpid(pid, &status, WNOHANG)
            if observed == pid { break }
            if observed < 0 && errno == EINTR { continue }
            guard observed == 0 else { throw ApplicationArchiveError.archiveFailed }
            let timedOut = ProcessInfo.processInfo.systemUptime - started > processTimeout
            var metadata = stat()
            let oversized = output.map { fstat($0, &metadata) == 0 && metadata.st_size > limits.archiveBytes } ?? false
            if Task.isCancelled || timedOut || oversized {
                terminateChild(pid)
                try Task.checkCancellation()
                throw timedOut ? ApplicationArchiveError.timeout : ApplicationArchiveError.limitExceeded
            }
            usleep(25_000)
        }
        try Task.checkCancellation()
        guard status == 0 else { throw ApplicationArchiveError.archiveFailed }
    }

    private func terminateChild(_ pid: pid_t) {
        // Only this operation's own spawned archiving process is terminated.
        kill(pid, SIGTERM)
        var status: Int32 = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while ProcessInfo.processInfo.systemUptime < deadline {
            let observed = waitpid(pid, &status, WNOHANG)
            if observed == pid || (observed < 0 && errno != EINTR) { return }
            usleep(25_000)
        }
        kill(pid, SIGKILL)
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    }
}
