import Foundation
import XCTest
@testable import FootprintCore

final class SimulatorTests: XCTestCase {
    private let identifier = "00000000-0000-4000-8000-000000000001"
    private let runtime = "com.apple.CoreSimulator.SimRuntime.iOS-99-0"

    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url.resolvingSymlinksInPath()
    }

    private func write(_ data: Data, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func writePlist(_ object: [String: Any], at url: URL) throws {
        try write(PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0), at: url)
    }

    func testPosterStoreMixedFilesAndTinyAppAreSeparated() throws {
        let root = try fixture()
        let folder = root.appendingPathComponent("CoreSimulator/Devices/" + identifier)
        let data = folder.appendingPathComponent("data")
        try writePlist(["name": "Sample phone", "runtime": runtime, "UDID": identifier],
                       at: folder.appendingPathComponent("device.plist"))
        let store = data.appendingPathComponent("Library/Application Support/PRBPosterExtensionDataStore/1/Extensions")
        try write(Data(repeating: 4, count: 65536), at: store.appendingPathComponent("Composite.atx"))
        try write(Data(repeating: 8, count: 65536), at: store.appendingPathComponent("nested/Background.ATX"))
        try write(Data(count: 4096), at: store.appendingPathComponent("settings.plist"))
        try write(Data(count: 2048), at: data.appendingPathComponent("Library/Wallpaper/image.atx"))
        try write(Data(count: 512), at: data.appendingPathComponent("Library/Caches/com.apple.coresymbolicationd/t"))
        try write(Data(count: 256), at: data.appendingPathComponent("Library/Caches/other/t"))
        try write(Data(count: 100), at: data.appendingPathComponent("var/db/diagnostics/log"))
        try write(Data(count: 50), at: data.appendingPathComponent("var/db/uuidtext/log"))
        try write(Data(count: 37), at: data.appendingPathComponent("private/var/MobileAsset/asset"))
        try write(Data(count: 295), at: data.appendingPathComponent("Unknown/state"))

        let bundle = data.appendingPathComponent("Containers/Bundle/Application/B/Demo.app")
        let container = data.appendingPathComponent("Containers/Data/Application/D")
        let shared = data.appendingPathComponent("Containers/Shared/AppGroup/G")
        let metadata = ".com.apple.mobile_container_manager.metadata.plist"
        try writePlist(["CFBundleIdentifier": "org.example.demo"], at: bundle.appendingPathComponent("Info.plist"))
        try writePlist(["MCMMetadataIdentifier": "org.example.demo"], at: container.appendingPathComponent(metadata))
        try writePlist(["MCMMetadataIdentifier": "group.example.demo"], at: shared.appendingPathComponent(metadata))
        try write(Data(count: 14), at: container.appendingPathComponent("Documents/notes"))

        let inventory = try Inventory.scan(roots: [root.path])
        let devices = try SimulatorInspector.inspect(inventory)
        XCTAssertEqual(devices.count, 1)
        let device = try XCTUnwrap(devices.first)
        XCTAssertEqual(device.status, "Runtime availability unknown")
        XCTAssertEqual(device.categories["Poster snapshots"]?.logical, 131072)
        XCTAssertEqual(device.categories["Other poster data"]?.logical, 4096)
        XCTAssertEqual(device.posterStore.logical, 135168)
        XCTAssertEqual(device.categories["Other wallpaper"]?.logical, 2048)
        XCTAssertEqual(device.categories["Developer caches"]?.logical, 512)
        XCTAssertEqual(device.categories["Other caches"]?.logical, 256)
        XCTAssertEqual(device.categories["Logs"]?.logical, 150)
        XCTAssertEqual(device.categories["Runtime assets"]?.logical, 37)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(device.categories["Unclassified"]).logical, 295)
        XCTAssertEqual(device.categories["App data"], inventory.usage(canonical(container.path)))
        XCTAssertLessThan(inventory.usage(canonical(container.path)).logical, 1024)
        XCTAssertEqual(device.apps.count, 3)
        XCTAssertEqual(device.apps.filter { $0.identifier == "org.example.demo" }.count, 2)
        XCTAssertEqual(device.apps.first { $0.identifier == "group.example.demo" }?.usage,
                       device.categories["Shared containers"])
        XCTAssertEqual(device.categories.values.reduce(.zero, +), inventory.usage(canonical(folder.path)))
        XCTAssertTrue(device.categories.values.allSatisfy { $0.allocated >= 0 && $0.logical >= 0 })
    }

    func testRegistryAndUnmatchedFoldersAreIndependentEvidence() throws {
        let root = try fixture()
        let devices = root.appendingPathComponent("CoreSimulator/Devices")
        let missing = "00000000-0000-4000-8000-000000000002"
        let absentPair = "00000000-0000-4000-8000-000000000003"
        let orphan = "00000000-0000-4000-8000-000000000004"
        let unavailable = "00000000-0000-4000-8000-000000000005"
        try writePlist([
            "DefaultDevices": [runtime: ["demo": identifier, "missing": missing, "invalid": "../../outside"]],
            "DevicePairs": ["pair": ["companion": identifier, "gizmo": absentPair]]
        ], at: devices.appendingPathComponent("device_set.plist"))
        try writePlist(["name": "Mock", "UDID": identifier], at: devices.appendingPathComponent(identifier + "/device.plist"))
        try writePlist(["CFBundleIdentifier": runtime], at: root.appendingPathComponent("Mock.simruntime/Contents/Info.plist"))
        try writePlist(["name": "Earlier", "isAvailable": false, "runtime": "Mock-1"],
                       at: devices.appendingPathComponent(unavailable + "/device.plist"))
        try write(Data(count: 101), at: devices.appendingPathComponent(orphan + "/data/unknown"))
        let result = try SimulatorInspector.inspect(Inventory.scan(roots: [root.path]))
        XCTAssertEqual(result.count, 5)
        let map = Dictionary(uniqueKeysWithValues: result.map { ($0.udid, $0) })
        XCTAssertEqual(map[identifier]?.runtime, runtime)
        XCTAssertEqual(map[identifier]?.status, "Runtime bundle observed")
        XCTAssertEqual(map[unavailable]?.status, "Reported unavailable")
        XCTAssertEqual(map[orphan]?.status, "Unmatched folder")
        XCTAssertEqual(map[orphan]?.usage.logical, 101)
        XCTAssertEqual(map[missing]?.status, "Listed, no folder observed")
        XCTAssertEqual(map[absentPair]?.usage, .zero)
        XCTAssertFalse(FileManager.default.fileExists(atPath: devices.appendingPathComponent(missing).path))
    }

    func testNestedCustomSimulatorSet() throws {
        let root = try fixture()
        let set = root.appendingPathComponent("Testing/Alternate")
        try writePlist(["Devices": [identifier: ["name": "Alternate"]]],
                       at: set.appendingPathComponent("device_set.plist"))
        try write(Data(count: 64), at: set.appendingPathComponent(identifier + "/data/item"))
        let result = try SimulatorInspector.inspect(Inventory.scan(roots: [root.path]))
        XCTAssertEqual(result.map(\.name), ["Alternate"])
        XCTAssertEqual(result.first?.usage.logical, 64)
    }

    func testSingleDeviceRootDoesNotReadMetadataSymlink() throws {
        let root = try fixture()
        let device = root.appendingPathComponent("CoreSimulator/Devices/" + identifier)
        try write(Data(count: 19), at: device.appendingPathComponent("data/file"))
        let outside = root.appendingPathComponent("elsewhere.plist")
        try writePlist(["name": "Outside fixture"], at: outside)
        let link = device.appendingPathComponent("device.plist")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let result = try SimulatorInspector.inspect(Inventory.scan(roots: [device.path]))
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.status, "Unmatched folder")
        XCTAssertEqual(result.first?.usage.logical, 19)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), outside.path)
    }
}
