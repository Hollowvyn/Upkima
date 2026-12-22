import Darwin
import RuleCore

extension Identity {
    init(_ item: stat) {
        self.init(device: item.st_dev, inode: item.st_ino)
    }
}

extension FileTimestamp {
    init(_ time: timespec) {
        self.init(seconds: time.tv_sec, nanoseconds: time.tv_nsec)
    }
}

extension Snapshot {
    init(_ item: stat) {
        self.init(identity: Identity(item), size: item.st_size, birth: FileTimestamp(item.st_birthtimespec),
                  modified: FileTimestamp(item.st_mtimespec), changed: FileTimestamp(item.st_ctimespec))
    }
}
