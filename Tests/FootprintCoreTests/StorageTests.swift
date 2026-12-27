import Foundation
import XCTest
@testable import FootprintCore

final class StorageTests: XCTestCase {
    func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testNestedRootsHardLinksAndSymlinks() throws {
        let root = try temp(), other = try temp()
        let folder = root.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = root.appendingPathComponent("payload")
        try Data(count: 4096).write(to: original)
        try FileManager.default.linkItem(at: original, to: folder.appendingPathComponent("copy"))
        try Data(count: 1000).write(to: other.appendingPathComponent("unrelated"))
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: other)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("loop"), withDestinationURL: root)
        let scan = try Scanner.scan(roots: [folder.path, root.path, root.path])
        XCTAssertEqual(scan.report.roots, [canonical(root.path)])
        XCTAssertEqual(scan.report.total.logical, 4096)
        XCTAssertEqual(scan.report.coverage.duplicateLinks, 1)
        XCTAssertEqual(scan.report.coverage.skippedLinks, 2)
        XCTAssertEqual(scan.children(of: canonical(root.path)).map(\.path), [canonical(folder.path)])
        XCTAssertNil(scan.folder(canonical(alias.path)))
        let inv = try Inventory.scan(roots: [root.path])
        XCTAssertNil(inv.read(alias.path + "/unrelated"))
        XCTAssertNil(inv.read(other.path + "/unrelated"))
        XCTAssertNil(inv.read(canonical(original.path), limit: 10))
        XCTAssertTrue(try Scanner.scan(roots: [alias.path]).report.roots.isEmpty)
    }

    func testSparseFileMissingRootAndDeveloperFolders() throws {
        let root = try temp()
        let names = ["Xcode/DerivedData", "Xcode/Archives", "Tests.xcresult", "Src/node_modules",
                     "Src/.build", "CoreSimulator/Images", "Logs/CoreSimulator", "CoreSimulator/Caches"]
        for name in names {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let file = root.appendingPathComponent("sparse")
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 8_388_608)
        try handle.close()
        let scan = try Scanner.scan(roots: [root.path, root.path + "/unobserved"])
        XCTAssertEqual(scan.report.total.logical, 8_388_608)
        XCTAssertLessThanOrEqual(scan.report.total.allocated, scan.report.total.logical)
        XCTAssertEqual(scan.report.coverage.unreadable, 1)
        XCTAssertEqual(Set(scan.report.developerFolders.map(\.kind)),
                       ["DerivedData", "Archives", "Test results", "Dependencies", "Build output", "Runtimes", "Logs", "Developer caches"])
        XCTAssertFalse(scan.report.volumes.isEmpty)
    }

    func testExplicitHistoryOnlyAndGrowth() throws {
        let root = try temp(), outside = try temp()
        let dir = root.appendingPathComponent("Artifacts")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let history = History(directory: outside.appendingPathComponent("History"))
        let first = try Scanner.scan(roots: [root.path])
        XCTAssertTrue(try history.load().isEmpty)
        XCTAssertNil(try history.record(first).report.delta)
        try Data(count: 9000).write(to: dir.appendingPathComponent("output"))
        let second = try history.record(Scanner.scan(roots: [root.path]))
        XCTAssertEqual(second.report.changes.first?.path, canonical(dir.path))
        XCTAssertEqual(second.report.delta?.logical, 9000)
        XCTAssertEqual(try history.load().count, 2)
        let separate = try Scanner.scan(roots: [dir.path])
        XCTAssertNil(try history.record(separate).report.delta)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["Artifacts"])
        for _ in 0..<10 { _ = try history.record(second) }
        XCTAssertEqual(try history.load().count, 8)
    }

    func testRedactionRejectsPrivateFields() throws {
        let root = try temp()
        func save(_ text: String, _ name: String) throws {
            let path = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: path)
        }
        try save("ref: refs/heads/secret-branch", "private-repo/.git/HEAD")
        try save("body", "private-repo/.git/objects/object")
        try save("[remote \"origin\"]\nurl = https://private.example/local.git", "private-repo/.git/config")
        let device = "CoreSimulator/Devices/hidden-machine"
        try save("<plist version=\"1.0\"><dict><key>name</key><string>private-user</string></dict></plist>", device + "/device.plist")
        try save("<plist version=\"1.0\"><dict><key>MCMMetadataIdentifier</key><string>org.example.private</string></dict></plist>",
                 device + "/data/Containers/Data/Application/secret/.com.apple.mobile_container_manager.metadata.plist")
        let scan = try Scanner.scan(roots: [root.path, root.path + "/private-error"])
        let raw = String(decoding: try scan.report.json(), as: UTF8.self)
        let redacted = String(decoding: try scan.report.json(redacted: true), as: UTF8.self)
        for key in [root.path, "secret-branch", "private-repo", "org.example.private", "hidden-machine", "private-user", "private-error"] {
            XCTAssertTrue(raw.contains(key))
            XCTAssertFalse(redacted.contains(key))
        }
        XCTAssertFalse(raw.contains("private.example"))
        XCTAssertFalse(redacted.contains("private.example"))
        XCTAssertFalse(redacted.contains("scannedAt"))
        XCTAssertTrue(redacted.contains("\"schemaVersion\" : 1"))
        XCTAssertTrue(redacted.contains("\"redacted\" : true"))
    }

    func testDemoBreakdownAndSerialization() throws {
        let report = try Demo.makeScan().report
        let phone = try XCTUnwrap(report.simulators.first)
        XCTAssertGreaterThan(phone.posterStore.allocated, 100 * phone.categories["App data"]!.allocated)
        XCTAssertEqual(report.delta?.allocated, 7_700_000_000)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let json = try decoder.decode(Report.self, from: report.json())
        XCTAssertEqual(report.simulators, json.simulators)
        XCTAssertEqual(report.repositories, json.repositories)
        XCTAssertEqual(report.total, json.total)
    }

    func testCancelledTaskDoesNotReturnPartialScan() async throws {
        let root = try temp().path
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try Scanner.scan(roots: [root])
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }
}

extension StorageTests {
    func testCLIAndAppReadTheSameReport() throws {
        let directory = Bundle(for: StorageTests.self).bundleURL.deletingLastPathComponent()
        let cli = directory.appendingPathComponent("footprint")
        guard FileManager.default.isExecutableFile(atPath: cli.path) else {
            throw XCTSkip("Build the footprint product next to the test bundle to run this integration test.")
        }
        let root = try temp()
        let device = root.appendingPathComponent("CoreSimulator/Devices/Example/data")
        try FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)
        try Data(count: 4096).write(to: device.appendingPathComponent("fixture"))
        let app = try FootprintCore.Scanner.scan(roots: [root.path]).report
        func output(_ args: [String]) throws -> Data {
            let p = Process(), pipe = Pipe()
            p.executableURL = cli
            p.arguments = args
            p.standardOutput = pipe
            try p.run()
            let response = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
            return response
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let cliReport = try decoder.decode(Report.self, from: output(["--json", root.path]))
        XCTAssertEqual(cliReport.simulators, app.simulators)
        XCTAssertEqual(cliReport.total, app.total)
        XCTAssertEqual(cliReport.largest, app.largest)
        XCTAssertEqual(try output(["--redacted", root.path]), try app.json(redacted: true) + Data([10]))
    }
}
