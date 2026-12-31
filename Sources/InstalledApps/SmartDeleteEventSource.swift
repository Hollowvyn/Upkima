import CoreServices
import Darwin
import Foundation

package struct SmartDeleteWatchScope: Sendable {
    package enum Kind: Equatable, Sendable { case applications, trash }
    package let url: URL
    package let kind: Kind

    package init(url: URL, kind: Kind) {
        self.url = url
        self.kind = kind
    }
}

/// The stream carries wakeups, not authority to inspect event paths. A full
/// scoped observation subsumes all pending events, so a one-slot buffer is
/// enough even when the callback is faster than the inventory worker.
package struct SmartDeleteEvents: Sendable {
    package let changes: AsyncStream<Void>
    private let stopHandler: @Sendable () -> Void

    package init(changes: AsyncStream<Void>, stop: @escaping @Sendable () -> Void) {
        self.changes = changes
        stopHandler = stop
    }

    package func stop() { stopHandler() }
}

package enum SmartDeleteEventSource {
    package static func live(_ scopes: [SmartDeleteWatchScope]) throws -> SmartDeleteEvents {
        guard !scopes.isEmpty else { throw SmartDeleteMonitorError.unavailable }
        let paths = try scopes.map { scope in
            guard let components = ApplicationDataIdentity.physicalComponents(of: scope.url) else {
                throw SmartDeleteMonitorError.unavailable
            }
            return "/" + components.joined(separator: "/")
        }
        let channel = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let sink = Sink(scopes: scopes, wake: channel.continuation)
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
            }, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, pointer, count, raw, flags, _ in
            guard let pointer else { return }
            let sink = Unmanaged<Sink>.fromOpaque(pointer).takeUnretainedValue()
            guard count <= 1_024,
                  let paths = Unmanaged<CFArray>.fromOpaque(raw).takeUnretainedValue() as? [String],
                  paths.count == count else {
                sink.wake.yield()
                return
            }
            for (index, path) in paths.enumerated() where SmartDeleteEventFilter.relevant(path: path, flag: flags[index], scopes: sink.scopes) {
                sink.wake.yield()
                return
            }
        }
        let flags = kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
        let unique = Array(Set(paths)).sorted()
        guard let stream = FSEventStreamCreate(nil, callback, &context, unique as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               0.5, FSEventStreamCreateFlags(flags)) else {
            channel.continuation.finish()
            throw SmartDeleteMonitorError.unavailable
        }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "Upkima.smart-delete-events", qos: .utility))
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            channel.continuation.finish()
            throw SmartDeleteMonitorError.unavailable
        }
        let owner = StreamOwner(stream, wake: channel.continuation)
        return SmartDeleteEvents(changes: channel.stream, stop: { owner.stop() })
    }

    private final class Sink: Sendable {
        let scopes: [SmartDeleteWatchScope]
        let wake: AsyncStream<Void>.Continuation

        init(scopes: [SmartDeleteWatchScope], wake: AsyncStream<Void>.Continuation) {
            self.scopes = scopes
            self.wake = wake
        }
    }

    /// The C stream reference cannot conform to Sendable. The lock makes its
    /// ownership transfer to a single stop call atomic; callbacks own only the
    /// immutable retained Sink and never access the reference.
    private final class StreamOwner: @unchecked Sendable {
        private let lock = NSLock()
        private var stream: FSEventStreamRef?
        private let wake: AsyncStream<Void>.Continuation

        init(_ stream: FSEventStreamRef, wake: AsyncStream<Void>.Continuation) {
            self.stream = stream
            self.wake = wake
        }

        func stop() {
            let reference = lock.withLock {
                defer { stream = nil }
                return stream
            }
            wake.finish()
            if let reference {
                FSEventStreamStop(reference)
                FSEventStreamInvalidate(reference)
                FSEventStreamRelease(reference)
            }
        }

        deinit { stop() }
    }
}

enum SmartDeleteEventFilter {
    static func relevant(path: String, flag: FSEventStreamEventFlags, scopes: [SmartDeleteWatchScope]) -> Bool {
        let ambiguous = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs
            | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
            | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
        if flag & ambiguous != 0 { return true }
        let change = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
            | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemInodeMetaMod)
        guard flag & change != 0 else { return false }
        let candidate = normalized(path)
        for scope in scopes {
            let prefix = normalized(scope.url.path) + "/"
            guard candidate.hasPrefix(prefix) else { continue }
            let components = candidate.dropFirst(prefix.count).split(separator: "/")
            if scope.kind == .trash {
                // A direct folder moved into Trash can contain an app that
                // used to live beneath an installed application root. A
                // structural change is only a wakeup; the observer checks
                // exact prior ancestor identities before probing a suffix.
                if components.first?.hasSuffix(".app") == true { return true }
                let structural = FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed
                    | kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved)
                if flag & structural != 0 {
                    if components.count == 1, flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0 { return true }
                    if components.last?.hasSuffix(".app") == true { return true }
                }
            } else {
                if components.contains(where: { $0.hasSuffix(".app") }) { return true }
                let directoryStructure = FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed
                    | kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved)
                if flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0, flag & directoryStructure != 0 {
                    return true
                }
            }
        }
        return false
    }

    private static func normalized(_ path: String) -> String {
        var result = path.precomposedStringWithCanonicalMapping.lowercased()
        while result.count > 1 && result.hasSuffix("/") { result.removeLast() }
        let dataAlias = "/system/volumes/data"
        if result.hasPrefix(dataAlias + "/") { result.removeFirst(dataAlias.count) }
        if ["/var/", "/tmp/", "/etc/"].contains(where: result.hasPrefix) { result = "/private" + result }
        return result
    }
}
