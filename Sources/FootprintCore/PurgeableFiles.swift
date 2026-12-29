import Darwin

/// Optional per-file observations from the selected roots only. Marked files
/// can share blocks and macOS chooses whether to reclaim them.
public struct PurgeableFiles: Equatable, Sendable {
    public private(set) var inspected = 0
    public private(set) var unknown = 0
    public private(set) var marked = 0
    public private(set) var allocated: Int64 = 0
    public private(set) var possiblyShared: Int64 = 0

    mutating func add(flags: UInt64?, allocated size: Int64) {
        guard let flags else { unknown += 1; return }
        inspected += 1
        guard flags & UInt64(EF_IS_PURGEABLE) != 0 else { return }
        marked += 1
        allocated += size
        if flags & UInt64(EF_MAY_SHARE_BLOCKS) != 0 { possiblyShared += size }
    }

    // Request only descriptor-relative metadata. The returned attribute bitmap
    // precedes the file ID and extended flags. Require the complete record and
    // matching identity rather than treating unsupported attributes as zero.
    static func flags(at folder: Int32, name: String, inode: ino_t) -> UInt64? {
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS) | UInt32(ATTR_CMN_FILEID)
        request.forkattr = UInt32(ATTR_CMNEXT_EXT_FLAGS)
        struct Attributes {
            var length: UInt32 = 0
            var returned = attribute_set_t()
            var identifier: UInt64 = 0
            var flags: UInt64 = 0
        }
        var result = Attributes()
        let size = MemoryLayout<Attributes>.size
        guard size == 40, getattrlistat(folder, name, &request, &result, size,
                UInt(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)) == 0,
              result.length == size, result.returned.commonattr & UInt32(ATTR_CMN_FILEID) != 0,
              result.returned.forkattr & request.forkattr != 0, result.identifier == inode else { return nil }
        return result.flags
    }
}
