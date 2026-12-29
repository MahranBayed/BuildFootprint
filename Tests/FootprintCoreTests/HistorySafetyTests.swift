import Darwin
import Foundation
import XCTest
@testable import FootprintCore

final class HistorySafetyTests: XCTestCase {
    private let fm = FileManager.default
    private let filename = "baselines-v1.json"

    private func fixture() throws -> URL {
        let url = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testLoadingIsReadOnlyAndRecordingCreatesPrivateStorage() throws {
        let root = try fixture()
        let folder = root.appending(path: "Support/History")
        let history = History(directory: folder)
        XCTAssertEqual(try history.load(), [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [])
        let scan = try Demo.makeScan()
        _ = try history.record(scan)
        XCTAssertEqual(try history.load(), [scan.baseline])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [filename])
        for (url, mode) in [(folder, 0o700), (folder.appending(path: filename), 0o600)] {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, mode)
        }
    }

    func testSymlinkedParentCannotCreateDirectoriesOrReadHistory() throws {
        let root = try fixture(), target = try fixture()
        let link = root.appending(path: "alias")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let history = History(directory: link.appending(path: "nested"))
        XCTAssertThrowsError(try history.record(Demo.makeScan()))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: target.path), [])
        _ = try History(directory: target).record(Demo.makeScan())
        XCTAssertThrowsError(try History(directory: link).load())
        XCTAssertThrowsError(try History(directory: link).record(Demo.makeScan()))
    }

    func testRefusesSymlinksHardLinksAndPipes() throws {
        let root = try fixture(), other = try fixture()
        let history = History(directory: root)
        let scan = try Demo.makeScan()
        _ = try History(directory: other).record(scan)
        let source = other.appending(path: filename), file = root.appending(path: filename)
        let original = try Data(contentsOf: source)
        func expectRefusal() throws {
            XCTAssertThrowsError(try history.load())
            XCTAssertThrowsError(try history.record(scan))
            XCTAssertEqual(try Data(contentsOf: source), original)
        }
        try fm.createSymbolicLink(at: file, withDestinationURL: source)
        try expectRefusal()
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: file.path), source.path)
        try fm.removeItem(at: file)
        try fm.linkItem(at: source, to: file)
        try expectRefusal()
        try fm.removeItem(at: file)
        XCTAssertEqual(mkfifo(file.path, 0o600), 0)
        try expectRefusal()
    }

    func testInsecurePermissionsAndCorruptOrOversizedFilesAreNotOverwritten() throws {
        let folder = try fixture(), scan = try Demo.makeScan()
        let history = History(directory: folder), file = folder.appending(path: filename)
        _ = try history.record(scan)
        for (url, safeMode) in [(folder, 0o700), (file, 0o600)] {
            try fm.setAttributes([.posixPermissions: safeMode | 0o040], ofItemAtPath: url.path)
            XCTAssertThrowsError(try history.load())
            XCTAssertThrowsError(try history.record(scan))
            try fm.setAttributes([.posixPermissions: safeMode], ofItemAtPath: url.path)
            XCTAssertEqual(try history.load(), [scan.baseline])
        }
        let bad = Baseline(date: Date(), roots: scan.report.roots, total: .init(logical: .min, allocated: 0), sizes: [:])
        for data in [Data("{".utf8), try JSONEncoder().encode([bad])] {
            try data.write(to: file)
            XCTAssertThrowsError(try history.load())
            XCTAssertThrowsError(try history.record(scan))
            XCTAssertEqual(try Data(contentsOf: file), data)
        }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 32 * 1_024 * 1_024)
        try handle.close()
        XCTAssertThrowsError(try history.load()) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadCorruptFile)
        }
        XCTAssertThrowsError(try history.record(scan))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [filename])
    }

    func testDeniedReadAndWritePreservePreviousHistory() throws {
        guard geteuid() != 0 else { throw XCTSkip("Root bypasses POSIX access checks") }
        let folder = try fixture(), scan = try Demo.makeScan()
        let history = History(directory: folder), file = folder.appending(path: filename)
        _ = try history.record(scan)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        XCTAssertThrowsError(try history.load())
        XCTAssertThrowsError(try history.record(scan))
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        XCTAssertThrowsError(try history.record(scan))
        XCTAssertEqual(try history.load(), [scan.baseline])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [filename])
    }

    func testAlreadyCancelledTaskCreatesNoHistory() async throws {
        let root = try fixture(), scan = try Demo.makeScan()
        let history = History(directory: root.appending(path: "History"))
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            XCTAssertThrowsError(try history.load()) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertThrowsError(try history.record(scan)) { XCTAssertTrue($0 is CancellationError) }
        }
        try await task.value
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [])
    }

    func testCancellationWhileLockedPreservesSavedBaseline() async throws {
        let folder = try fixture(), scan = try Demo.makeScan()
        let history = History(directory: folder)
        _ = try history.record(scan)
        let lock = open(folder.path, O_RDONLY | O_DIRECTORY)
        guard lock >= 0 else { return XCTFail("Could not open fixture directory") }
        defer { close(lock) }
        XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0)
        let task = Task.detached { try history.record(scan) }
        try await Task.sleep(for: .milliseconds(40))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(try history.load(), [scan.baseline])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [filename])
    }
}
