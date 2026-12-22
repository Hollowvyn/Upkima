import Darwin
import Foundation
import RuleCore

enum FileReadiness {
    static let busyCreationDate = Date(timeIntervalSince1970: -753_549_904)

    static func isMarkedBusy(_ name: String, in directory: Int32, metadata: stat) -> Bool {
        if metadata.st_flags & UInt32(SF_DATALESS) != 0 { return true }
        if metadata.st_birthtimespec.tv_sec == Int(busyCreationDate.timeIntervalSince1970) { return true }

        // A transfer can reserve the full size of the destination at the
        // outset. Avoid opening either file or following a sidecar symlink.
        var sidecar = stat()
        for suffix in SystemFileFilter.transferMarkers {
            if fstatat(directory, name + suffix, &sidecar, AT_SYMLINK_NOFOLLOW) == 0 { return true }
            if errno != ENOENT && errno != ENAMETOOLONG { return true }
        }
        return false
    }
}
