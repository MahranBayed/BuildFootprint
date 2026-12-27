import Foundation

/// A small in-memory example for exploring the app without granting disk access.
public enum Demo {
    public static func makeScan() throws -> Scan {
        func mb(_ value: Int64) -> Usage { .init(logical: value * 1_000_000, allocated: value * 1_000_000) }
        let root = "/Example"
        let git = root + "/Projects"
        let owner = git + "/Daybook"
        let linked = git + "/Daybook-Maps"
        let dev = root + "/Developer"
        let xcode = dev + "/Xcode"
        let core = dev + "/CoreSimulator"
        let devices = core + "/Devices"
        let phone = devices + "/Demo-Phone"
        let tablet = devices + "/Demo-Tablet"
        let app = phone + "/Notes"
        let sizes: [String: Usage] = [
            root: mb(47_300), git: mb(6_500), owner: mb(4_500), owner + "/.git": mb(900),
            linked: mb(2_000), dev: mb(40_800), xcode: mb(24_000), xcode + "/DerivedData": mb(16_800),
            xcode + "/Archives": mb(7_200), core: mb(16_800), devices: mb(16_800), phone: mb(14_400),
            tablet: mb(2_400), app: mb(20), phone + "/Poster snapshots": mb(12_600)
        ]
        let inv = Inventory.example(root: root, sizes: sizes)
        let trees = [
            WorkingTree(path: owner, branch: "main", status: "Main", usage: mb(3_600)),
            WorkingTree(path: linked, branch: "feature/maps", status: "Linked", usage: mb(2_000))
        ]
        let repo = Repository(path: owner, commonDirectory: owner + "/.git", shared: mb(900), worktrees: trees)
        let sims = [
            SimulatorDevice(name: "iPhone Studio", udid: "Demo-Phone", runtime: "iOS 26", path: phone,
                status: "Runtime bundle observed", usage: mb(14_400),
                categories: ["Poster snapshots": mb(12_600), "App data": mb(20), "Logs": mb(180),
                             "Other wallpaper": mb(500), "Unclassified": mb(1_100)],
                apps: [SimulatorApp(identifier: "org.example.Notes", path: app, usage: mb(20), kind: "App data")]),
            SimulatorDevice(name: "iPad Studio", udid: "Demo-Tablet", runtime: "iOS 18", path: tablet,
                status: "Reported unavailable", usage: mb(2_400),
                categories: ["Shared containers": mb(1_800), "Unclassified": mb(600)], apps: [])
        ]
        let folders = sizes.keys.filter { $0 != root }.map { Scanner.folder($0, inv) }.sorted(by: Folder.larger)
        let report = Report(schemaVersion: 1, scannedAt: Date(), roots: [root], volumes: inv.volumes,
                            total: inv.usage(root), coverage: inv.coverage, repositories: [repo],
                            simulators: sims, developerFolders: folders.filter { $0.kind != "Folder" }, largest: folders)
        let before = Baseline(date: report.scannedAt.addingTimeInterval(-86400), roots: [root],
                              total: mb(39_600), sizes: [phone + "/Poster snapshots": mb(5_800),
                               xcode + "/DerivedData": mb(15_600), owner: mb(4_800)])
        return Scan(report: report, inventory: inv).comparing(with: before)
    }
}
