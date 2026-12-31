import Darwin
import Foundation

extension Directory {
    /// Date Added is the time of insertion into this directory. Unsupported
    /// volumes leave the clock empty, with no modification-date fallback.
    func arrivalDate(_ name: String) -> Date? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_ADDEDTIME)
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 32) { bytes in
            guard getattrlistat(fd, name, &attributes, bytes.baseAddress, bytes.count, UInt(FSOPT_NOFOLLOW)) == 0 else { return nil }
            let data = UnsafeRawBufferPointer(bytes)
            let length = Int(data.loadUnaligned(as: UInt32.self))
            let offset = MemoryLayout<UInt32>.size
            guard length >= offset + MemoryLayout<timespec>.size, length <= bytes.count else { return nil }
            let value = data.loadUnaligned(fromByteOffset: offset, as: timespec.self)
            guard value.tv_sec > 0, (0..<1_000_000_000).contains(value.tv_nsec) else { return nil }
            return Date(timeIntervalSince1970: Double(value.tv_sec) + Double(value.tv_nsec) / 1_000_000_000)
        }
    }
}
