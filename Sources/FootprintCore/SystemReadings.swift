import Darwin
import Foundation

/// Volatile readings for the dashboard. Never stored in a Report, Baseline or CLI export.
public struct MemoryReading: Sendable {
    public let physical: Int64
    public let unused: Int64?
    public let available: Int64?
    public let fileBacked: Int64?
    public let purgeable: Int64?
    public let compressor: Int64?
    public let swapUsed: Int64?
    public let appFootprint: Int64?
    public var inUse: Int64? { available.map { physical - $0 } }

    // The free queue already includes speculative pages. It is a conservative
    // estimate of immediately available memory, not every reclaimable page.
    init(physical: Int64, pageSize: UInt64, vm: vm_statistics64?, swap: Int64?, footprint: Int64?) {
        self.physical = physical
        self.swapUsed = swap
        self.appFootprint = footprint
        func bytes(_ count: UInt32) -> Int64? {
            guard let n = checkedBytes(UInt64(count), pageSize), n <= physical else { return nil }
            return n
        }
        available = vm.flatMap { bytes($0.free_count) }
        unused = vm.flatMap { stats in
            guard stats.free_count >= stats.speculative_count, bytes(stats.free_count) != nil else { return nil }
            return bytes(stats.free_count - stats.speculative_count)
        }
        fileBacked = vm.flatMap { bytes($0.external_page_count) }
        purgeable = vm.flatMap { bytes($0.purgeable_count) }
        compressor = vm.flatMap { bytes($0.compressor_page_count) }
    }

    public static func read() -> Self {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var pageSize: vm_size_t = 0
        var vm = vm_statistics64()
        let words = MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(words)
        let status = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: words) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        let ok = status == KERN_SUCCESS && count == words && host_page_size(host, &pageSize) == KERN_SUCCESS
        var swap = xsw_usage()
        var length = MemoryLayout<xsw_usage>.size
        let hasSwap = sysctlbyname("vm.swapusage", &swap, &length, nil, 0) == 0 && length == MemoryLayout<xsw_usage>.size
        return Self(physical: Int64(clamping: ProcessInfo.processInfo.physicalMemory),
                    pageSize: UInt64(pageSize), vm: ok ? vm : nil,
                    swap: hasSwap ? Int64(exactly: swap.xsu_used) : nil, footprint: currentFootprint())
    }

    public static func currentFootprint() -> Int64? {
        var info = task_vm_info_data_t()
        let words = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(words)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: words) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS,
              let offset = MemoryLayout<task_vm_info_data_t>.offset(of: \.phys_footprint),
              Int(count) * MemoryLayout<integer_t>.size >= offset + MemoryLayout.size(ofValue: info.phys_footprint)
        else { return nil }
        return Int64(exactly: info.phys_footprint)
    }

    public static var example: Self {
        var vm = vm_statistics64()
        vm.free_count = 262_144
        vm.speculative_count = 32_768
        vm.external_page_count = 350_000
        vm.purgeable_count = 65_536
        vm.compressor_page_count = 98_304
        return Self(physical: 24 << 30, pageSize: 16_384, vm: vm,
                    swap: 512 << 20, footprint: 82 << 20)
    }
}

func checkedBytes(_ blocks: UInt64, _ size: UInt64) -> Int64? {
    let (bytes, overflow) = blocks.multipliedReportingOverflow(by: size)
    guard !overflow, size > 0 else { return nil }
    return Int64(exactly: bytes)
}

public struct DiskReading: Sendable {
    public let volume: Volume
    public let fileSystemFree: Int64?
    public let important: Int64?
    public let opportunistic: Int64?
    public let isAPFS: Bool
    let device: dev_t

    init(volume: Volume, fileSystemFree: Int64?, important: Int64?, opportunistic: Int64?,
         isAPFS: Bool, device: dev_t) {
        self.volume = volume
        self.isAPFS = isAPFS
        self.device = device
        func valid(_ value: Int64?) -> Int64? {
            guard let value, value >= 0, value <= volume.capacity else { return nil }
            return value
        }
        self.fileSystemFree = valid(fileSystemFree)
        self.important = valid(important)
        self.opportunistic = valid(opportunistic)
    }

    /// This difference is policy-dependent. Neither budget measures purgeable files.
    public var additionalHeadroom: Int64? {
        important.map { max(0, $0 - volume.available) }
    }

    public func availableChange(from earlier: DiskReading) -> Int64? {
        guard device == earlier.device, volume.path == earlier.volume.path else { return nil }
        return volume.available - earlier.volume.available
    }

    public static func read(path input: String) -> Self? {
        guard input.hasPrefix("/"), !input.utf8.contains(0), !input.split(separator: "/").contains("..") else { return nil }
        let path = canonical(input)
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat(), fs = statfs()
        guard fstat(fd, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0,
              fstatfs(fd, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0,
              let volume = Volume.measured(path: path, fs: fs) else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                       .volumeAvailableCapacityForOpportunisticUsageKey])
        // Discard readings if a removable volume or folder was swapped during the query.
        let check = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard check >= 0 else { return nil }
        defer { close(check) }
        var after = stat()
        guard fstat(check, &after) == 0, after.st_dev == info.st_dev, after.st_ino == info.st_ino else { return nil }
        let apfs = withUnsafeBytes(of: &fs.f_fstypename) { $0.prefix(while: { $0 != 0 }).elementsEqual("apfs".utf8) }
        return Self(volume: volume, fileSystemFree: checkedBytes(fs.f_bfree, UInt64(fs.f_bsize)),
                    important: values?.volumeAvailableCapacityForImportantUsage,
                    opportunistic: values?.volumeAvailableCapacityForOpportunisticUsage,
                    isAPFS: apfs, device: info.st_dev)
    }

    public static let example = Self(volume: Volume(path: "/Example", capacity: 500_000_000_000,
                                                    free: 143_400_000_000),
                                     fileSystemFree: 145_000_000_000, important: 168_300_000_000,
                                     opportunistic: 112_600_000_000, isAPFS: true, device: 0)
}

extension Volume {
    static func measured(path: String, fs: statfs) -> Self? {
        let block = UInt64(fs.f_bsize)
        guard let capacity = checkedBytes(fs.f_blocks, block), capacity > 0,
              let available = checkedBytes(fs.f_bavail, block), available <= capacity else { return nil }
        return Volume(path: path, capacity: capacity, free: available)
    }
}
