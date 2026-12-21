import CoreServices
import Foundation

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

/// A notification only asks for another full inspection. Keeping a single
/// outstanding signal bounds the backlog during large directory changes.
final class FileWatcher {
    let changes: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation
    private let events: FSEventStreamRef
    private let periodic: Task<Void, Never>

    init(path: String, reconciliationInterval: Duration = .seconds(60)) throws {
        let channel = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        changes = channel.stream
        signal = channel.continuation
        events = try Self.subscribe(path, to: channel.continuation)

        let interval = max(reconciliationInterval, .milliseconds(50))
        periodic = Task.detached(priority: .utility) { [output = channel.continuation] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { break }
                if case .terminated = output.yield() { break }
            }
        }
    }

    func rescan() { signal.yield() }

    deinit {
        periodic.cancel()
        signal.finish()
        FSEventStreamStop(events)
        FSEventStreamInvalidate(events)
        FSEventStreamRelease(events)
    }

    // The stream owns its callback context until Core Services releases
    // the last outstanding notification, even if the owner has stopped.
    private final class Sink: Sendable {
        let output: AsyncStream<Void>.Continuation
        init(_ output: AsyncStream<Void>.Continuation) { self.output = output }
    }

    private static func subscribe(_ path: String, to output: AsyncStream<Void>.Continuation) throws -> FSEventStreamRef {
        let sink = Sink(output)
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
            | kFSEventStreamCreateFlagNoDefer
        let emit: FSEventStreamCallback = { _, pointer, _, _, _, _ in
            guard let pointer else { return }
            Unmanaged<Sink>.fromOpaque(pointer).takeUnretainedValue().output.yield()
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
