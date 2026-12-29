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
    public var purgeable: PurgeableFiles? { inventory.purgeable }
    private let inventory: Inventory
    init(report: Report, inventory: Inventory) {
        self.report = report
        self.inventory = inventory
    }
    public func children(of path: String) -> [Folder] {
        inventory.children(path).map { Scanner.folder($0, inventory) }.sorted(by: Folder.larger)
    }
    public func loadChildren(of path: String) throws -> (rows: [Folder], direct: Usage) {
        try Task.checkCancellation()
        var direct = inventory.usage(path)
        var rows = try inventory.children(path).map { child in
            try Task.checkCancellation()
            direct = direct - inventory.usage(child)
            return Scanner.folder(child, inventory)
        }
        try rows.sort {
            try Task.checkCancellation()
            return Folder.larger($0, $1)
        }
        return (rows, direct)
    }
    public func folder(_ path: String) -> Folder? {
        inventory.directories[path] == nil ? nil : Scanner.folder(path, inventory)
    }
    public func modifiedAt(_ path: String) -> Date? { inventory.directories[path]?.modifiedAt }
    public func canReveal(_ path: String) -> Bool { inventory.canReveal(path) }
    public func comparing(with previous: Baseline?) -> Self {
        var next = self
        next.report.delta = nil
        next.report.previousDate = nil
        next.report.changes = []
        guard let previous, previous.roots == report.roots else { return next }
        next.report.delta = report.total - previous.total
        next.report.previousDate = previous.date
        next.report.changes = previous.sizes.compactMap { path, old in
            guard let now = inventory.directories[path]?.usage, now != old else { return nil }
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
            for tree in repo.worktrees { sizes[tree.path] = inventory.directories[tree.path]?.usage }
        }
        for sim in report.simulators { sizes[sim.path] = inventory.directories[sim.path]?.usage }
        for root in report.roots {
            for child in inventory.children(root) { sizes[child] = inventory.directories[child]?.usage }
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
        Folder(path: path, usage: inv.usage(path), kind: kind(path, name: component(path)) ?? "Folder")
    }
    private static func component(_ path: String) -> Substring {
        guard let slash = path.lastIndex(of: "/") else { return path[...] }
        return path[path.index(after: slash)...]
    }
    private static func kind(_ path: String, name: Substring) -> String? {
        switch name {
        case "DerivedData": return "DerivedData"
        case "Archives" where path.hasSuffix("/Xcode/Archives"): return "Archives"
        case ".build", "build", ".dart_tool", ".gradle", ".next", "target", ".turbo", ".cxx": return "Build output"
        case "node_modules", "Pods", ".pub-cache", ".npm", "Carthage", "SourcePackages", ".venv", ".cargo", ".cocoapods":
            return "Dependencies"
        case "Test" where path.hasSuffix("/Logs/Test"): return "Test results"
        case "Images" where path.hasSuffix("/CoreSimulator/Images"),
             "Volumes" where path.hasSuffix("/CoreSimulator/Volumes"),
             "Runtimes" where path.hasSuffix("/Profiles/Runtimes"): return "Runtimes"
        case "Devices" where path.hasSuffix("/CoreSimulator/Devices"): return "Simulator devices"
        case "CoreSimulator" where path.hasSuffix("/Logs/CoreSimulator"),
             "Xcode" where path.hasSuffix("/Logs/Xcode"): return "Logs"
        case "Caches" where path.hasSuffix("/CoreSimulator/Caches"),
             "com.apple.dt.Xcode" where path.hasSuffix("/Caches/com.apple.dt.Xcode"),
             "org.swift.swiftpm" where path.hasSuffix("/Caches/org.swift.swiftpm"),
             "CocoaPods" where path.hasSuffix("/Caches/CocoaPods"),
             "iOS DeviceSupport" where path.hasSuffix("/Developer/Xcode/iOS DeviceSupport"),
             "Previews" where path.hasSuffix("/Developer/Xcode/UserData/Previews"): return "Developer caches"
        default: break
        }
        if name.hasSuffix(".xcarchive") { return "Archives" }
        if name.hasSuffix(".xcresult") { return "Test results" }
        if name.hasSuffix(".simruntime") { return "Runtimes" }
        return nil
    }

    /// Gather candidates while ranking folders so neither inspector needs to revisit
    /// every directory. Git files and custom device sets were indexed during the walk.
    struct Index {
        private(set) var gitCandidates = Set<String>()
        private(set) var deviceSets: Set<String>
        private(set) var runtimeBundles = [String]()
        private(set) var developer = [Folder]()
        private(set) var largest = [Folder]()

        init(_ inv: Inventory) throws {
            try Task.checkCancellation()
            deviceSets = inv.deviceSets
            let roots = Set(inv.roots)
            let limit = 200
            var cutoff: Folder?
            for (path, entry) in inv.directories {
                try Task.checkCancellation()
                let name = component(path)
                let classification = kind(path, name: name)
                if name == ".git" { gitCandidates.insert(path) }
                if name == "objects" { gitCandidates.insert((path as NSString).deletingLastPathComponent) }
                if classification == "Simulator devices" { deviceSets.insert(path) }
                if classification == "Runtimes", name.hasSuffix(".simruntime") { runtimeBundles.append(path) }

                let row = Folder(path: path, usage: entry.usage, kind: classification ?? "Folder")
                if classification != nil { developer.append(row) }
                // Empty directories and one-block files frequently tie. Keep the same
                // path tiebreaker as the final sort to avoid repeatedly sorting them.
                if let cutoff, !Folder.larger(row, cutoff) { continue }
                if roots.contains(path) { continue }
                largest.append(row)
                if largest.count >= 2 * limit {
                    largest.sort(by: Folder.larger)
                    largest.removeLast(limit)
                    cutoff = largest.last
                }
            }
            largest.sort(by: Folder.larger)
            if largest.count > limit { largest.removeLast(largest.count - limit) }
            try developer.sort {
                try Task.checkCancellation()
                return Folder.larger($0, $1)
            }
        }
    }

    public static func scan(roots: [String], progress: @Sendable (Int) -> Void = { _ in }) throws -> Scan {
        try scanWithProgress(roots: roots) { event in
            if case let .reading(folders, _) = event { progress(folders) }
        }
    }

    public enum Progress: Sendable {
        case reading(folders: Int, files: Int)
        case ranking, repositories, simulators
    }

    public static func scanWithProgress(roots: [String], inspectPurgeable: Bool = false,
                                        progress: @Sendable (Progress) -> Void) throws -> Scan {
        let inv = try Inventory.scan(roots: roots, inspectPurgeable: inspectPurgeable) {
            progress(.reading(folders: $0, files: $1))
        }
        progress(.ranking)
        let index = try Index(inv)
        progress(.repositories)
        let repos = try RepositoryInspector.inspect(inv, index: index)
        progress(.simulators)
        let sims = try SimulatorInspector.inspect(inv, index: index)
        try Task.checkCancellation()
        let total = inv.roots.reduce(Usage.zero) { $0 + inv.usage($1) }
        let report = Report(schemaVersion: 1, scannedAt: Date(), roots: inv.roots, volumes: inv.volumes,
                            total: total, coverage: inv.coverage, repositories: repos, simulators: sims,
                            developerFolders: index.developer, largest: index.largest)
        return Scan(report: report, inventory: inv)
    }
}
