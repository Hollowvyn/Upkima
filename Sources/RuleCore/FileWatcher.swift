// Forel - A native macOS file-automation app
// Copyright (C) 2026  Lab421
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// Modified for Folder Rules, 2026-12-19. One stream per folder. No file event
// paths are read or retained. Changes and a low-frequency reconciliation
// signal request only a top-level rescan.

import CoreServices
import Foundation

/// FSEvents owns this signal, independently of the session's lifetime. An
/// already queued callback can safely run after the session has been stopped.
private final class ChangeSignal: Sendable {
    let continuation: AsyncStream<Void>.Continuation

    init(_ continuation: AsyncStream<Void>.Continuation) {
        self.continuation = continuation
    }
}

final class FileWatcher {
    let changes: AsyncStream<Void>
    private let signal: ChangeSignal
    private let stream: FSEventStreamRef

    private let reconciliation: Task<Void, Never>

    init(path: String, reconciliationInterval: Duration = .seconds(60)) throws {
        let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        changes = events
        let signal = ChangeSignal(continuation)
        self.signal = signal
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(signal).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                return UnsafeRawPointer(Unmanaged<ChangeSignal>.fromOpaque(info).retain().toOpaque())
            },
            release: { info in
                if let info { Unmanaged<ChangeSignal>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, _, _, _, _ in
                guard let info else { return }
                Unmanaged<ChangeSignal>.fromOpaque(info).takeUnretainedValue().continuation.yield()
            },
            &context,
            [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.35,
            UInt32(kFSEventStreamCreateFlagWatchRoot)
        )
        guard let stream else { throw WatchFailure.unavailable }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "FolderRules.filewatcher"))
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            throw WatchFailure.unavailable
        }
        self.stream = stream

        // The signal is coalesced with pending events. A continuous-clock sleep
        // also expires across wake, recovering changes missed by FSEvents.
        reconciliation = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                do { try await Task.sleep(for: reconciliationInterval) }
                catch { break }
                signal.continuation.yield()
            }
        }
    }

    func rescan() {
        signal.continuation.yield()
    }

    deinit {
        reconciliation.cancel()
        signal.continuation.finish()
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
