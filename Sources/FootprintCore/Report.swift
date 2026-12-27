import Foundation

public struct Folder: Codable, Sendable, Equatable, Identifiable {
    public var id: String { path }
    public let path: String
    public let usage: Usage
    public let kind: String
    public var name: String { (path as NSString).lastPathComponent }
    public var caution: String {
        switch kind {
        case "DerivedData", "Build output", "Dependencies", "Developer caches":
            "Rebuilds or downloads may be needed."
        case "Archives": "May contain irreplaceable builds and debug symbols."
        case "Test results", "Logs": "May contain debugging evidence or private data."
        case "Simulator devices", "Runtimes": "May contain app state or an installed runtime."
        default: "May include source code or personal files."
        }
    }
    static func larger(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.usage.allocated == rhs.usage.allocated { return lhs.path < rhs.path }
        return lhs.usage.allocated > rhs.usage.allocated
    }
}

public struct Change: Codable, Sendable, Equatable {
    public let path: String
    public let delta: Usage
}

public struct Report: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let scannedAt: Date
    public let roots: [String]
    public let volumes: [Volume]
    public let total: Usage
    public let coverage: Coverage
    public let repositories: [Repository]
    public let simulators: [SimulatorDevice]
    public let developerFolders: [Folder]
    public let largest: [Folder]
    public internal(set) var previousDate: Date?
    public internal(set) var delta: Usage?
    public internal(set) var changes: [Change] = []

    public func json(redacted: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        if redacted { return try encoder.encode(PublicSummary(self)) }
        return try encoder.encode(self)
    }
}

// Explicit allowlist. Never serialize arbitrary text, paths, timestamps or identifiers here.
private struct PublicSummary: Encodable {
    let schemaVersion = 1
    let redacted = true
    let total: Usage
    let delta: Usage?
    let folderCount: Int
    let fileCount: Int
    let unreadable: Int
    let repositoryCount: Int
    let worktreeCount: Int
    let deviceCount: Int
    let simulatorBytes: [String: Usage]
    init(_ report: Report) {
        total = report.total
        delta = report.delta
        folderCount = report.coverage.folders
        fileCount = report.coverage.files
        unreadable = report.coverage.unreadable
        repositoryCount = report.repositories.count
        worktreeCount = report.repositories.reduce(0) { $0 + $1.worktrees.count }
        deviceCount = report.simulators.count
        var safe = [String: Usage]()
        for key in ["Poster snapshots", "Other poster data", "Other wallpaper", "App bundles", "App data",
                    "Shared containers", "Extension data", "Developer caches", "Logs", "Runtime assets",
                    "Other caches", "Unclassified"] {
            safe[key] = report.simulators.reduce(.zero) { $0 + $1.categories[key, default: .zero] }
        }
        simulatorBytes = safe
    }
}

public struct Scan: Sendable {
    public private(set) var report: Report
    private let inventory: Inventory
    init(report: Report, inventory: Inventory) {
        self.report = report
        self.inventory = inventory
    }
    public func children(of path: String) -> [Folder] {
        inventory.children(path).map { Scanner.folder($0, inventory) }.sorted(by: Folder.larger)
    }
    public func folder(_ path: String) -> Folder? {
        inventory.directories[path] == nil ? nil : Scanner.folder(path, inventory)
    }
    public func comparing(with previous: Baseline?) -> Self {
        var next = self
        next.report.delta = nil
        next.report.previousDate = nil
        next.report.changes = []
        guard let previous, previous.roots == report.roots else { return next }
        next.report.delta = report.total - previous.total
        next.report.previousDate = previous.date
        next.report.changes = previous.sizes.compactMap { path, old in
            guard let now = inventory.directories[path], now != old else { return nil }
            return Change(path: path, delta: now - old)
        }.sorted {
            if $0.delta.allocated == $1.delta.allocated { return $0.path < $1.path }
            return $0.delta.allocated > $1.delta.allocated
        }
        return next
    }
    public var baseline: Baseline {
        var sizes = [String: Usage]()
        for folder in report.largest + report.developerFolders { sizes[folder.path] = folder.usage }
        for repo in report.repositories {
            for tree in repo.worktrees { sizes[tree.path] = inventory.directories[tree.path] }
        }
        for sim in report.simulators { sizes[sim.path] = inventory.directories[sim.path] }
        for root in report.roots {
            for child in inventory.children(root) { sizes[child] = inventory.directories[child] }
        }
        return Baseline(date: report.scannedAt, roots: report.roots, total: report.total, sizes: sizes)
    }
}

public enum Scanner {
    public static var defaultRoots: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [home] + ["/Library/Developer/CoreSimulator", "/Library/Developer/Xcode"].filter {
            FileManager.default.fileExists(atPath: $0)
        }
    }
    public static var localRoots: [String] {
        var roots = ["/System/Volumes/Data"]
        let local = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey],
                                                         options: [.skipHiddenVolumes]) ?? []
        for url in local where url.path.hasPrefix("/Volumes/") &&
        (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true {
            roots.append(url.path)
        }
        return roots
    }

    static func folder(_ path: String, _ inv: Inventory) -> Folder {
        Folder(path: path, usage: inv.usage(path), kind: kind(path) ?? "Folder")
    }
    private static func kind(_ path: String) -> String? {
        let name = path.split(separator: "/").last ?? ""
        switch name {
        case "DerivedData": return "DerivedData"
        case "Archives" where path.hasSuffix("/Xcode/Archives"): return "Archives"
        case ".build", "build", ".dart_tool", ".gradle", ".next", "target", ".turbo", ".cxx": return "Build output"
        case "node_modules", "Pods", ".pub-cache", ".npm", "Carthage", "SourcePackages", ".venv", ".cargo", ".cocoapods":
            return "Dependencies"
        default: break
        }
        if name.hasSuffix(".xcarchive") { return "Archives" }
        if name.hasSuffix(".xcresult") || path.hasSuffix("/Logs/Test") { return "Test results" }
        if name.hasSuffix(".simruntime") || path.hasSuffix("/CoreSimulator/Images")
            || path.hasSuffix("/CoreSimulator/Volumes") || path.hasSuffix("/Profiles/Runtimes") { return "Runtimes" }
        if path.hasSuffix("/CoreSimulator/Devices") { return "Simulator devices" }
        if path.hasSuffix("/Logs/CoreSimulator") || path.hasSuffix("/Logs/Xcode") { return "Logs" }
        if ["/CoreSimulator/Caches", "/Caches/com.apple.dt.Xcode", "/Caches/org.swift.swiftpm",
            "/Caches/CocoaPods", "/Developer/Xcode/iOS DeviceSupport", "/Developer/Xcode/UserData/Previews"]
            .contains(where: { path.hasSuffix($0) }) { return "Developer caches" }
        return nil
    }

    public static func scan(roots: [String], progress: @Sendable (Int) -> Void = { _ in }) throws -> Scan {
        let inv = try Inventory.scan(roots: roots, progress: progress)
        let repos = try RepositoryInspector.inspect(inv)
        let sims = try SimulatorInspector.inspect(inv)
        var largest: [Folder] = [], developer: [Folder] = []
        let limit = 200
        var threshold: Int64 = -1
        for (path, size) in inv.directories {
            try Task.checkCancellation()
            let classification = kind(path)
            let row = Folder(path: path, usage: size, kind: classification ?? "Folder")
            if classification != nil { developer.append(row) }
            if size.allocated >= threshold && !inv.roots.contains(path) {
                largest.append(row)
                if largest.count >= 2 * limit {
                    largest.sort(by: Folder.larger)
                    largest.removeLast(limit)
                    threshold = largest.last!.usage.allocated
                }
            }
        }
        let total = inv.roots.reduce(Usage.zero) { $0 + inv.usage($1) }
        let report = Report(schemaVersion: 1, scannedAt: Date(), roots: inv.roots, volumes: inv.volumes,
                            total: total, coverage: inv.coverage, repositories: repos, simulators: sims,
                            developerFolders: developer.sorted(by: Folder.larger),
                            largest: Array(largest.sorted(by: Folder.larger).prefix(limit)))
        return Scan(report: report, inventory: inv)
    }
}
