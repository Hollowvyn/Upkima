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
// Modified for Folder Rules on 2026-12-19. Only check regular files. Support
// metadata checks relative to an already-open watched directory.

import Darwin
import Foundation

enum FileReadiness {
    /// 14 February 1946 08:34:56 UTC, Finder's "busy" creation date.
    static let busyCreationDate = Date(timeIntervalSince1970: -753_549_904)

    /// Finder historically used a local time. Allow for any time zone.
    private static let busyTolerance: TimeInterval = 24 * 60 * 60

    static func isMarkedBusy(_ name: String, in directory: Int32, metadata: stat) -> Bool {
        let created = TimeInterval(metadata.st_birthtimespec.tv_sec)
        if abs(created - busyCreationDate.timeIntervalSince1970) <= busyTolerance { return true }

        // Firefox can reserve an empty target. aria2 preallocates nonempty
        // targets and keeps a sidecar until its transfer is complete. A writer
        // can stall longer than our settling interval, even at its final size.
        var sibling = stat()
        for suffix in [".part", ".aria2", ".crdownload"] {
            if fstatat(directory, name + suffix, &sibling, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        }
        return false
    }
}
