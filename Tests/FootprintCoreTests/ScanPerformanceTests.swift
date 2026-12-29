import Foundation
import XCTest
@testable import FootprintCore

final class ScanPerformanceTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    func testManyEqualSizesPreserveOrderAndSmallDeveloperFolders() throws {
        let root = try fixture()
        let names = (0..<1024).map { "item-\($0)" }
        for name in names + ["z/DerivedData", "z/build", "z/Logs/Test", "z/Xcode/Archives"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name),
                                                    withIntermediateDirectories: true)
        }
        try Data(count: 8192).write(to: root.appendingPathComponent("item-999/payload"))
        let report = try FootprintCore.Scanner.scan(roots: [root.path]).report
        let expected = ["item-999"] + names.filter { $0 != "item-999" }.sorted().prefix(199)
        XCTAssertEqual(report.largest.map(\.name), Array(expected))
        XCTAssertEqual(Set(report.developerFolders.map(\.kind)),
                       ["DerivedData", "Build output", "Test results", "Archives"])
        XCTAssertEqual(report.coverage.folders, 1032)
    }

    func testCandidateListsStaySmallAndDeduplicateStorePaths() throws {
        let root = "/Example"
        var sizes = [root: Usage.zero]
        for index in 0..<4096 {
            sizes[root + "/Packages/Library-\(index)"] = .zero
        }
        for name in ["Owner/.git", "Owner/.git/objects", "Vendor/objects", "CoreSimulator/Devices",
                     "CoreSimulator/Images", "Example.simruntime", "Other/Devices", "Other/Images"] {
            sizes[root + "/" + name] = .zero
        }
        let index = try FootprintCore.Scanner.Index(Inventory.example(root: root, sizes: sizes))
        XCTAssertEqual(index.gitCandidates, [root + "/Owner/.git", root + "/Vendor"])
        XCTAssertEqual(index.deviceSets, [root + "/CoreSimulator/Devices"])
        XCTAssertEqual(index.runtimeBundles, [root + "/Example.simruntime"])
        XCTAssertEqual(index.developer.count, 3)
        XCTAssertEqual(index.largest.count, 200)
    }

    func testSingleScanFindsStoresCheckoutsSetsAndRuntimeBundles() throws {
        let root = try fixture()
        func write(_ contents: String, _ relative: String) throws {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
        }
        try write("ref: refs/heads/main", "Owner/.git/HEAD")
        try write("pack", "Owner/.git/objects/pack")
        try write("ref: refs/heads/topic", "Owner/.git/worktrees/Topic/HEAD")
        try write("../../../../Topic/.git", "Owner/.git/worktrees/Topic/gitdir")
        try write("gitdir: ../Owner/.git/worktrees/Topic", "Topic/.git")
        try write("ref: refs/heads/bare", "Bare/HEAD")
        try write("pack", "Bare/objects/pack")
        try write("ref: refs/heads/empty", "Empty/.git/HEAD")
        try write("", "Malformed/.git/HEAD")
        try write("decoy", "Unrelated/objects/payload")
        try write("{ CFBundleIdentifier = example; }", "Test.simruntime/Contents/Info.plist")
        try write("{ runtime = example; }", "CoreSimulator/Devices/Phone/device.plist")
        try write("{}", "Custom/device_set.plist")
        try write("{}", "Custom/Tablet/device.plist")
        let bundle = "CoreSimulator/Devices/Phone/data/Containers/Bundle/Application/ID"
        try write("{ CFBundleIdentifier = later; }", bundle + "/Z.app/Info.plist")
        try write("{ CFBundleIdentifier = first; }", bundle + "/A.app/Info.plist")
        try write("{ MCMMetadataIdentifier = fallback; }", bundle + "/.com.apple.mobile_container_manager.metadata.plist")
        let other = "CoreSimulator/Devices/Phone/data/Containers/Bundle/Application/Other"
        try write("{}", other + "/NoID.app/Info.plist")
        try write("{ MCMMetadataIdentifier = fallback; }", other + "/.com.apple.mobile_container_manager.metadata.plist")
        let report = try FootprintCore.Scanner.scan(roots: [root.path]).report
        XCTAssertEqual(report.repositories.count, 4)
        XCTAssertTrue(report.repositories.flatMap(\.worktrees).contains { $0.status == "Main · HEAD unavailable" })
        XCTAssertEqual(report.repositories.flatMap(\.worktrees).compactMap(\.branch), ["empty", "main", "topic"])
        XCTAssertEqual(Set(report.simulators.map(\.udid)), ["Phone", "Tablet"])
        let phone = try XCTUnwrap(report.simulators.first { $0.udid == "Phone" })
        XCTAssertEqual(phone.status, "Runtime bundle observed")
        XCTAssertEqual(Set(phone.apps.map(\.identifier)), ["first", "fallback"])
    }

    func testCancelledEmptyInspectionDoesNotReturnSuccess() async throws {
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            let inventory = Inventory.example(root: "/Example", sizes: [:])
            XCTAssertThrowsError(try RepositoryInspector.inspect(inventory)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertThrowsError(try SimulatorInspector.inspect(inventory)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertThrowsError(try FootprintCore.Scanner.scan(roots: [])) { XCTAssertTrue($0 is CancellationError) }
        }
        try await task.value
    }

    func testCancellingAtEachAnalysisStageDiscardsTheScan() async throws {
        let root = try fixture().path
        let stages: [FootprintCore.Scanner.Progress] = [.ranking, .repositories, .simulators]
        for stage in stages {
            let task = Task.detached {
                try FootprintCore.Scanner.scanWithProgress(roots: [root]) { progress in
                    switch (stage, progress) {
                    case (.ranking, .ranking), (.repositories, .repositories), (.simulators, .simulators):
                        withUnsafeCurrentTask { $0?.cancel() }
                    default: break
                    }
                }
            }
            do {
                _ = try await task.value
                XCTFail("Cancelled analysis should not return a partial scan")
            } catch is CancellationError {}
        }
    }

    func testFolderLoadingReportsDirectBytesAndHonorsCancellation() async throws {
        let root = try fixture()
        let child = root.appendingPathComponent("child")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try Data(count: 42).write(to: root.appendingPathComponent("direct"))
        try Data(count: 512).write(to: child.appendingPathComponent("nested"))
        let scan = try FootprintCore.Scanner.scan(roots: [root.path])
        let path = try XCTUnwrap(scan.report.roots.first)
        let result = try scan.loadChildren(of: path)
        XCTAssertEqual(result.rows, scan.children(of: path))
        XCTAssertEqual(result.direct.logical, 42)
        XCTAssertEqual(result.rows.reduce(result.direct) { $0 + $1.usage }, scan.report.total)
        for directory in [path, path + "/child"] {
            let task = Task.detached {
                withUnsafeCurrentTask { $0?.cancel() }
                return try scan.loadChildren(of: directory)
            }
            do {
                _ = try await task.value
                XCTFail("Cancelled folder loading should not return rows")
            } catch is CancellationError {}
        }
    }
}
