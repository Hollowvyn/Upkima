import CoreServices
import Foundation
import RuleCore
import os

enum WatchFailure: LocalizedError {
    case unavailable, inaccessible

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "macOS couldn’t start monitoring this folder. Try starting automatic moves again."
        case .inaccessible:
            "The original folder is no longer available. Check access and choose the folder again."
        }
    }
}

/// A full scan subsumes any pending paths. Cap memory even when the consumer
/// is blocked on a large folder and macOS delivers a sustained event storm.
enum ScanRequest: Sendable, Equatable {
    case full
    case items(Set<String>)

    static let limit = 1_024

    mutating func merge(_ other: Self) {
        guard case .items(var names) = self, case .items(let more) = other else {
            self = .full
            return
        }
        names.formUnion(more)
        self = names.count > Self.limit ? .full : .items(names)
    }

    static func events(root: String, paths: [String], flags: UnsafeBufferPointer<FSEventStreamEventFlags>) -> Self? {
        guard paths.count == flags.count, paths.count <= limit else { return .full }
        let uncertain = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs
            | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
            | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount
            | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemIsHardlink
            | kFSEventStreamEventFlagItemIsLastHardlink)
        let prefix = root.hasSuffix("/") ? root : root + "/"
        var names = Set<String>()
        for (path, flag) in zip(paths, flags) {
            guard flag & uncertain == 0, path.hasPrefix(prefix) else { return .full }
            let name = String(path.dropFirst(prefix.count))
            guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0) else { return .full }
            // Rules only act on immediate children. A sidecar may change
            // readiness for another path, including on case-insensitive volumes.
            if name.contains("/") { continue }
            if SystemFileFilter.transferMarkers.contains(where: name.lowercased().hasSuffix) { return .full }
            names.insert(name)
        }
        return names.isEmpty ? nil : .items(names)
    }
}

/// Only wakeups can be dropped by AsyncStream. A synchronous FSEvents callback
/// and the consumer exchange the union of pending names under a short lock.
final class ScanSignals: Sendable {
    private let pending = OSAllocatedUnfairLock<ScanRequest?>(initialState: nil)
    private let channel = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    var changes: AsyncStream<Void> { channel.stream }

    func send(_ request: ScanRequest) {
        let bounded: ScanRequest
        if case .items(let names) = request, names.count > ScanRequest.limit { bounded = .full }
        else { bounded = request }
        let wake = pending.withLock { value in
            if value == nil { value = bounded; return true }
            value?.merge(bounded)
            return false
        }
        if wake { channel.continuation.yield() }
    }

    func take() -> ScanRequest? {
        pending.withLock { value in
            defer { value = nil }
            return value
        }
    }

    func finish() { channel.continuation.finish() }
}

final class FileWatcher {
    let signals = ScanSignals()
    private let events: FSEventStreamRef

    init(path: String, recursive: Bool = false) throws {
        // FSEvents uses physical paths even when a Foundation URL shortens
        // /private/var to /var. WatchRoot still validates the original root.
        guard let physical = realpath(path, nil) else { throw WatchFailure.inaccessible }
        defer { free(physical) }
        events = try Self.subscribe(String(cString: physical), to: signals, recursive: recursive)
    }

    deinit {
        signals.finish()
        FSEventStreamStop(events)
        FSEventStreamInvalidate(events)
        FSEventStreamRelease(events)
    }

    // The stream owns its callback context until Core Services releases
    // the last outstanding notification, even if the owner has stopped.
    private final class Sink: Sendable {
        let root: String
        let output: ScanSignals
        let recursive: Bool
        init(_ root: String, _ output: ScanSignals, _ recursive: Bool) {
            self.root = root
            self.output = output
            self.recursive = recursive
        }
    }

    private static func subscribe(_ path: String, to output: ScanSignals, recursive: Bool) throws -> FSEventStreamRef {
        let sink = Sink(path, output, recursive)
        defer { withExtendedLifetime(sink) {} }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(sink).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<Sink>.fromOpaque(pointer).retain()
                return pointer
            },
            release: { pointer in
                if let pointer { Unmanaged<Sink>.fromOpaque(pointer).release() }
            },
            copyDescription: nil
        )
        let flags = kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes
        let emit: FSEventStreamCallback = { _, pointer, count, raw, flags, _ in
            guard let pointer else { return }
            let sink = Unmanaged<Sink>.fromOpaque(pointer).takeUnretainedValue()
            // UseCFTypes supplies a borrowed array valid only during this callback.
            guard count <= ScanRequest.limit,
                  let paths = Unmanaged<CFArray>.fromOpaque(raw).takeUnretainedValue() as? [String] else {
                sink.output.send(.full)
                return
            }
            if sink.recursive { sink.output.send(.full); return }
            if let request = ScanRequest.events(root: sink.root, paths: paths,
                                                flags: UnsafeBufferPointer(start: flags, count: count)) {
                sink.output.send(request)
            }
        }
        guard let stream = FSEventStreamCreate(
            nil, emit, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.15, FSEventStreamCreateFlags(flags)
        ) else { throw WatchFailure.unavailable }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "FolderRules.file-events", qos: .utility))
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            throw WatchFailure.unavailable
        }
        return stream
    }
}
