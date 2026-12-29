import Foundation
import XCTest
import FootprintCore
@testable import BuildFootprint

final class WorkflowTests: XCTestCase {
    @MainActor func testSampleHistoryOptInDoesNotReadSavedPaths() async {
        let model = ExplorerModel()
        model.setHistory(true)
        XCTAssertTrue(model.demo)
        XCTAssertTrue(model.historyEnabled)
        XCTAssertNil(model.historyLoad)
        XCTAssertTrue(model.records.isEmpty)
        model.setHistory(false)
        XCTAssertFalse(model.historyEnabled)
    }

    func testPressureOnlyChangesOnDocumentedEvents() {
        XCTAssertEqual(Pressure.interpret([]), .waiting)
        XCTAssertEqual(Pressure.interpret(.normal), .normal)
        XCTAssertEqual(Pressure.interpret(.warning), .warning)
        XCTAssertEqual(Pressure.interpret([.critical, .warning]), .critical)
    }

    @MainActor private func waitUntil(_ predicate: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(10)
        while !predicate() {
            guard ContinuousClock.now < limit else { throw CocoaError(.executableRuntimeMismatch) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func fixture() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir
    }

    @MainActor func testCancellationAndUnreadableRootKeepPreviousView() async throws {
        let dir = try fixture()
        let model = ExplorerModel()
        let previous = try XCTUnwrap(model.scan?.report)
        model.scope = .folders([dir.path])
        model.run()
        model.cancel()
        try await waitUntil { model.work == nil }
        XCTAssertNotNil(model.notice)
        XCTAssertEqual(previous, model.scan?.report)
        XCTAssertNil(model.monitor.current)
        model.scope = .folders([dir.appendingPathComponent("missing").path])
        model.run()
        try await waitUntil { model.work == nil }
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.demo)
        XCTAssertEqual(previous, model.scan?.report)
    }

    @MainActor func testRefreshAndReleaseOnlyAffectTheInMemoryReport() async throws {
        let dir = try fixture()
        let file = dir.appendingPathComponent("payload")
        try Data(count: 4096).write(to: file)
        let model = ExplorerModel()
        XCTAssertFalse(model.canRelease)
        model.releaseScan()
        XCTAssertTrue(model.demo)
        model.scope = .folders([dir.path])
        model.run()
        try await waitUntil { model.work == nil && !model.monitor.refreshing }
        XCTAssertTrue(model.canRelease)
        XCTAssertFalse(model.demo)
        XCTAssertNotNil(model.monitor.current)
        let date = try XCTUnwrap(model.scan?.report.scannedAt)
        model.refreshSystem()
        try await waitUntil { !model.monitor.refreshing }
        XCTAssertEqual(model.scan?.report.scannedAt, date)
        XCTAssertNotNil(model.monitor.previous)
        model.run()
        try await waitUntil { model.work == nil && !model.monitor.refreshing }
        XCTAssertEqual(model.scan?.report.delta, .zero)
        model.releaseScan()
        try await waitUntil { !model.releasing && !model.monitor.refreshing }
        XCTAssertNotNil(model.release)
        XCTAssertNil(model.review)
        XCTAssertNil(model.scan)
        XCTAssertFalse(model.canRelease)
        XCTAssertEqual(try Data(contentsOf: file), Data(count: 4096))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["payload"])
    }
}
