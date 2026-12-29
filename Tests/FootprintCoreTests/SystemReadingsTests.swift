import Darwin
import Foundation
import XCTest
@testable import FootprintCore

final class SystemReadingsTests: XCTestCase {
    func testPurgeableAccountingSeparatesSharedBlocksAndUnavailableFlags() {
        var summary = PurgeableFiles()
        summary.add(flags: UInt64(EF_IS_PURGEABLE | EF_MAY_SHARE_BLOCKS), allocated: 4096)
        summary.add(flags: UInt64(EF_IS_PURGEABLE), allocated: 8192)
        summary.add(flags: UInt64(EF_MAY_SHARE_BLOCKS), allocated: 16_384)
        summary.add(flags: nil, allocated: 256)
        XCTAssertEqual(summary.inspected, 3)
        XCTAssertEqual(summary.unknown, 1)
        XCTAssertEqual(summary.marked, 2)
        XCTAssertEqual(summary.allocated, 12_288)
        XCTAssertEqual(summary.possiblyShared, 4096)
    }

    func testFileFlagsAreOptionalAndDoNotFollowLinksOrChangeRedaction() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("sample")
        try Data(count: 4096).write(to: file)
        try fm.createSymbolicLink(at: dir.appendingPathComponent("alias"), withDestinationURL: file)
        try fm.linkItem(at: file, to: dir.appendingPathComponent("duplicate"))
        let original = try FootprintCore.Scanner.scan(roots: [dir.path])
        XCTAssertNil(original.purgeable)
        let scan = try FootprintCore.Scanner.scanWithProgress(roots: [dir.path], inspectPurgeable: true) { _ in }
        let flags = try XCTUnwrap(scan.purgeable)
        XCTAssertEqual(flags.inspected + flags.unknown, 1)
        if DiskReading.read(path: dir.path)?.isAPFS == true {
            XCTAssertEqual(flags.inspected, 1)
        }
        XCTAssertEqual(scan.report.coverage.skippedLinks, 1)
        XCTAssertEqual(scan.report.coverage.duplicateLinks, 1)
        XCTAssertEqual(try original.report.json(redacted: true), try scan.report.json(redacted: true))
    }

    func testFreeAlreadyIncludesSpeculativeAndCachesDoNotAdd() throws {
        for page in [UInt64(4_096), 16_384] {
            var stats = vm_statistics64()
            stats.free_count = 10
            stats.speculative_count = 4
            stats.external_page_count = 60
            stats.inactive_count = 55
            stats.purgeable_count = 35
            stats.compressor_page_count = 6
            stats.total_uncompressed_pages_in_compressor = 30
            let size = Int64(page)
            let m = MemoryReading(physical: 100 * size, pageSize: page, vm: stats, swap: 98_765, footprint: nil)
            XCTAssertEqual(m.unused, 6 * size)
            XCTAssertEqual(m.available, 10 * size)
            XCTAssertEqual(m.inUse, 90 * size)
            XCTAssertEqual(m.fileBacked, 60 * size)
            XCTAssertEqual(m.purgeable, 35 * size)
            XCTAssertEqual(m.compressor, 6 * size)
            XCTAssertEqual(m.swapUsed, 98_765)
        }
    }

    func testUnsupportedAndInconsistentReadingsStayUnknown() {
        let empty = MemoryReading(physical: 1024, pageSize: 4096, vm: nil, swap: nil, footprint: nil)
        XCTAssertNil(empty.available)
        XCTAssertNil(empty.inUse)
        XCTAssertNil(empty.swapUsed)
        XCTAssertNil(empty.compressor)
        var stats = vm_statistics64()
        stats.free_count = 2
        stats.speculative_count = 3
        let odd = MemoryReading(physical: 4096, pageSize: 4096, vm: stats, swap: 0, footprint: nil)
        XCTAssertNil(odd.unused)
        XCTAssertNil(odd.inUse)
        XCTAssertEqual(odd.swapUsed, 0)
        XCTAssertNil(checkedBytes(.max, 2))
        XCTAssertNil(checkedBytes(1, 0))
        XCTAssertNil(checkedBytes(UInt64.max, 1))
    }

    func testVolumeSeparatesFileSystemAndAvailableBudgets() throws {
        var fs = statfs()
        fs.f_blocks = 1_000
        fs.f_bfree = 300
        fs.f_bavail = 200
        fs.f_bsize = 4_096
        let base = try XCTUnwrap(Volume.measured(path: "/Example", fs: fs))
        XCTAssertEqual(base.available, 819_200)
        XCTAssertEqual(base.capacity, 4_096_000)
        let first = DiskReading(volume: base, fileSystemFree: 1_228_800, important: 2_000_000,
                                opportunistic: 90_000, isAPFS: true, device: 42)
        XCTAssertEqual(first.fileSystemFree, 1_228_800)
        XCTAssertEqual(first.important, 2_000_000)
        XCTAssertEqual(first.additionalHeadroom, 1_180_800)
        XCTAssertEqual(first.opportunistic, 90_000)
        let next = DiskReading(volume: Volume(path: "/Example", capacity: 4_096_000, free: 800_000),
                               fileSystemFree: nil, important: 799_999, opportunistic: nil,
                               isAPFS: true, device: 42)
        XCTAssertEqual(next.availableChange(from: first), -19_200)
        XCTAssertEqual(next.additionalHeadroom, 0)
        let other = DiskReading(volume: base, fileSystemFree: nil, important: -42, opportunistic: 4_096_001,
                                isAPFS: true, device: 9)
        XCTAssertNil(other.availableChange(from: first))
        XCTAssertNil(other.opportunistic)
        XCTAssertNil(other.additionalHeadroom)
        fs.f_bavail = 1_100
        XCTAssertNil(Volume.measured(path: "/Example", fs: fs))
        fs.f_blocks = .max
        XCTAssertNil(Volume.measured(path: "/Example", fs: fs))
    }

    func testFolderSubstitutionAndSymlinkCannotBeRevealed() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Project")
        let saved = root.appendingPathComponent("Original")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let scan = try FootprintCore.Scanner.scan(roots: [root.path])
        let scannedPath = try XCTUnwrap(scan.report.largest.first?.path)
        XCTAssertEqual(scannedPath, canonical(folder.path))
        XCTAssertTrue(scan.canReveal(scannedPath))
        XCTAssertNotNil(scan.modifiedAt(scannedPath))
        XCTAssertFalse(scan.canReveal(root.deletingLastPathComponent().path))
        try fm.moveItem(at: folder, to: saved)
        try fm.createSymbolicLink(at: folder, withDestinationURL: saved)
        XCTAssertFalse(scan.canReveal(scannedPath))
        XCTAssertNil(DiskReading.read(path: folder.path))
        try fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        XCTAssertFalse(scan.canReveal(scannedPath))
        XCTAssertFalse(try Demo.makeScan().canReveal("/Example"))
        XCTAssertNil(DiskReading.read(path: root.path + "\0suffix"))
    }

    func testNativeCountersReturnSaneValuesWithoutLoggingSystemDetails() throws {
        let memory = MemoryReading.read()
        XCTAssertTrue(memory.physical > 0)
        XCTAssertTrue(memory.available != nil)
        XCTAssertTrue(memory.appFootprint != nil)
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = try XCTUnwrap(DiskReading.read(path: dir.path))
        XCTAssertTrue(disk.volume.capacity >= disk.volume.available)
    }

    func testRedactedPayloadStillUsesOnlyVersionOneAllowlist() throws {
        let scan = try Demo.makeScan()
        _ = try StorageReview(scan: scan)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: scan.report.json(redacted: true)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["schemaVersion", "redacted", "total", "delta", "folderCount", "fileCount",
                                        "unreadable", "repositoryCount", "worktreeCount", "deviceCount", "simulatorBytes"])
        XCTAssertEqual(json["schemaVersion"] as? Int, 1)
    }
}
