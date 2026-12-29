import AppKit
import SwiftUI
import XCTest
import FootprintCore
@testable import BuildFootprint

final class ViewTests: XCTestCase {
    @MainActor
    func testSampleViewsRenderWithoutScanning() async throws {
        _ = NSApplication.shared
        let model = ExplorerModel()
        let scan = try XCTUnwrap(model.scan)
        XCTAssertTrue(model.demo)
        XCTAssertNil(model.work)
        XCTAssertFalse(model.historyEnabled)
        XCTAssertNil(model.monitor.current)
        let review = try XCTUnwrap(model.review)
        let panels = [
            ("Overview", AnyView(VStack(spacing: 18) { Overview(scan: scan) })),
            ("Cleanup review", AnyView(VStack(spacing: 18) { StorageReviewView(review: review) })),
            ("Folders", AnyView(VStack(spacing: 18) { Folders(scan: scan) })),
            ("Worktrees", AnyView(VStack(spacing: 18) { Repositories(report: scan.report) })),
            ("Simulators", AnyView(VStack(spacing: 18) { Devices(report: scan.report) })),
            ("Developer", AnyView(VStack(spacing: 18) { DeveloperFolders(report: scan.report) })),
            ("History", AnyView(VStack(spacing: 18) { Timeline(report: scan.report) }))
        ]
        for (name, panel) in panels {
            let content = VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(name).font(.largeTitle.bold())
                    Spacer()
                    Text("Sample data").foregroundStyle(.secondary)
                }
                panel
            }
            .environment(model)
            .padding(24)
            .frame(width: 860)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor))
            let view = NSHostingView(rootView: content)
            view.appearance = NSAppearance(named: .aqua)
            view.frame = CGRect(origin: .zero, size: view.fittingSize)
            view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(view.bounds.size.height, 120, name)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 4_000, name)
            if let dir = ProcessInfo.processInfo.environment["BUILD_FOOTPRINT_SAMPLE_DIR"] {
                let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
                try png.write(to: url)
            }
        }
        XCTAssertNil(model.work)
        XCTAssertTrue(model.demo)
        XCTAssertNil(model.monitor.current)
    }
}
