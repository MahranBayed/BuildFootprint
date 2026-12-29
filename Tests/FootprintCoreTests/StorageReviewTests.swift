import Foundation
import XCTest
@testable import FootprintCore

final class StorageReviewTests: XCTestCase {
    private let home = "/Example"
    private let size = Usage(logical: 8_000, allocated: 4_096)

    // These are in-memory inventory entries only. No path is opened.
    private func fixture(_ paths: [String], days: Double = 1,
                         trees: [WorkingTree] = [], devices: [SimulatorDevice] = []) throws -> Scan {
        let sizes = Dictionary(uniqueKeysWithValues: paths.map { ($0, size) })
        let inv = Inventory.example(root: home, sizes: sizes)
        let date = (inv.directories.values.first?.modifiedAt ?? Date()).addingTimeInterval(days * 86_400)
        let folders = paths.map { FootprintCore.Scanner.folder($0, inv) }.filter { $0.kind != "Folder" }
        let repo = Repository(path: home, commonDirectory: home + "/.git", shared: .zero, worktrees: trees)
        let report = Report(schemaVersion: 1, scannedAt: date, roots: inv.roots, volumes: inv.volumes,
                            total: .zero, coverage: inv.coverage, repositories: trees.isEmpty ? [] : [repo],
                            simulators: devices, developerFolders: folders, largest: [])
        return Scan(report: report, inventory: inv)
    }

    private func device(_ path: String, _ status: String) -> SimulatorDevice {
        SimulatorDevice(name: "Device", udid: "Sample", runtime: nil, path: path,
                        status: status, usage: size, categories: [:], apps: [])
    }

    func testOnlyCurrentUsersObservedModuleCacheGetsSpecialPreview() throws {
        let derived = home + "/Library/Developer/Xcode/DerivedData"
        let module = derived + "/ModuleCache.noindex"
        let others = ["/Elsewhere" + module, module + ".backup", derived + "/Project/ModuleCache.noindex",
                      home + "/ModuleCache.noindex", home + "/Xcode/Archives", home + "/Tests.xcresult"]
        let decoys = try StorageReview(scan: fixture(others), home: home)
        XCTAssertEqual(decoys.count, 0)
        for path in [module, "/System/Volumes/Data" + module] {
            let scan = try fixture(others + [derived, path])
            let review = try StorageReview(scan: scan, home: home)
            XCTAssertEqual(review.entries.filter { $0.kind == .moduleCache }.map(\.path), [path])
            XCTAssertEqual(review.buildCount, 2)
            XCTAssertFalse(scan.canReveal(path), "Fictional inventory entries must never launch Finder")
        }
    }

    func testBuildContextAndIncompleteEvidence() throws {
        let repo = home + "/Project"
        let tree = WorkingTree(path: repo, branch: "main", status: "Main", usage: size)
        let builds = [repo + "/.build", home + "/Library/Caches/org.swift.swiftpm"]
        let unrelated = [home + "/Pictures/build", home + "/DerivedData", home + "/Caches/CocoaPods",
                         repo + "/.git/build", repo + "/node_modules", repo + "/Archives.xcarchive"]
        let scan = try fixture(builds + unrelated + [repo], trees: [tree])
        let review = try StorageReview(scan: scan, home: home)
        XCTAssertEqual(Set(review.entries.map(\.path)), Set(builds))
        XCTAssertTrue(review.entries.allSatisfy { $0.ageDays == 1 && $0.usage == size })
        XCTAssertEqual(review.worktreeCount, 0)
    }

    func testStatusIssuesAndAgeOperateIndependently() throws {
        let active = home + "/Checkout", phone = home + "/Phone"
        let trees = [
            WorkingTree(path: active, branch: "main", status: "Main", usage: size),
            WorkingTree(path: home + "/Locked", branch: nil, status: "Linked · Locked", usage: .zero)
        ]
        let devices = [device(phone, "Runtime availability unknown"),
                       device(home + "/Unmatched", "Unmatched folder"),
                       device(home + "/OlderRuntime", "Reported unavailable")]
        let paths = trees.map(\.path) + devices.map(\.path)
        let fresh = try StorageReview(scan: fixture(paths, days: 89.9, trees: trees, devices: devices))
        XCTAssertEqual(fresh.simulatorCount, 2)
        XCTAssertEqual(fresh.worktreeCount, 1)
        XCTAssertEqual(fresh.entries.last?.usage, Usage.zero)
        XCTAssertEqual(fresh.unmeasuredCount, 0)
        let old = try StorageReview(scan: fixture(paths, days: 90, trees: trees, devices: devices))
        XCTAssertEqual(old.worktreeCount, 2)
        XCTAssertEqual(old.simulatorCount, 3)
        XCTAssertEqual(old.count, 5)
        XCTAssertTrue(old.entries.allSatisfy { $0.ageDays == 90 })
        let future = try StorageReview(scan: fixture(paths, days: -1, trees: trees, devices: devices))
        XCTAssertEqual(future.count, fresh.count)
        XCTAssertTrue(future.entries.allSatisfy { $0.ageDays == nil })
    }

    func testUnverifiedRegistrationsCannotBorrowMeasuresOrOfferActions() throws {
        let names = ["Registration mismatch", "Registration path unknown · HEAD unavailable",
                     "Missing or unreadable", "Outside scan", "Main checkout not scanned", "Linked · Shared path"]
        let trees = names.enumerated().map { index, status in
            WorkingTree(path: home + "/Path\(index)", branch: nil, status: status, usage: .zero)
        }
        let devices = [device(home + "/Missing", "Listed, no folder observed")]
        let scan = try fixture(trees.map(\.path), days: 200, trees: trees, devices: devices)
        let review = try StorageReview(scan: scan)
        XCTAssertEqual(review.count, names.count + 1)
        XCTAssertEqual(review.unmeasuredCount, review.count)
        XCTAssertTrue(review.entries.allSatisfy {
            !$0.canInspect && $0.usage == nil && $0.modifiedAt == nil && $0.ageDays == nil
        })
    }

    func testControlCharactersCannotDisguiseInspectionTargets() throws {
        let paths = [home + "/Control\nfolder", home + "/Right\u{202E}Left"]
        let scan = try fixture(paths, devices: paths.map { device($0, "Unmatched folder") })
        let review = try StorageReview(scan: scan)
        XCTAssertEqual(review.simulatorCount, 2)
        XCTAssertTrue(review.entries.allSatisfy { !$0.canInspect && !paths.contains($0.path) })
    }

    func testReviewDoesNotChangeReportsOrRedactedExport() throws {
        let scan = try Demo.makeScan()
        let redacted = try scan.report.json(redacted: true)
        let review = try StorageReview(scan: scan)
        let bytes = review.entries.compactMap(\.usage?.allocated)
        XCTAssertEqual(bytes, bytes.sorted(by: >))
        XCTAssertEqual(try scan.report.json(redacted: true), redacted)
        XCTAssertFalse(String(decoding: redacted, as: UTF8.self).contains(home))
    }

    func testCancellationBeforeAnEmptyReview() async throws {
        let scan = try fixture([])
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try StorageReview(scan: scan)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled reviews should never replace the last complete result")
        } catch is CancellationError {}
    }
}
