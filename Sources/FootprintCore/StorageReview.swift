import Foundation

extension WorkingTree {
    /// A registration can point at an unrelated measured folder. Only an
    /// observed checkout with a unique assignment owns its reported bytes.
    public var ownsCheckoutBytes: Bool {
        let base = status.components(separatedBy: " · ").first
        return (base == "Main" || base == "Linked" || base == "Git metadata unavailable")
            && !status.contains("Shared path")
    }
}

/// A local view of an existing scan. Rows can overlap and never represent a
/// promise of reclaimable space. Nothing here reads or changes a checkout.
public struct StorageReview: Sendable {
    public enum Group: String, CaseIterable, Sendable {
        case builds = "Builds & caches", simulators = "Simulators", worktrees = "Git worktrees"
    }

    public enum Kind: String, Sendable {
        case derivedData = "Xcode DerivedData"
        case moduleCache = "Xcode module cache"
        case build = "Possible build output"
        case cache = "Developer cache"
        case simulator = "Simulator"
        case worktree = "Git worktree"

        public var group: Group {
            switch self {
            case .simulator: .simulators
            case .worktree: .worktrees
            default: .builds
            }
        }
    }

    public struct Entry: Sendable {
        public let kind: Kind
        public let path: String
        public let status: String
        public let usage: Usage?
        public let modifiedAt: Date?
        public let ageDays: Int?
        public let canInspect: Bool
    }

    public static let ageThresholdDays = 90
    public let entries: [Entry]
    private let groups: [Group: [Entry]]
    public let unmeasuredCount: Int
    public var count: Int { entries.count }
    public var buildCount: Int { entries(in: .builds).count }
    public var simulatorCount: Int { entries(in: .simulators).count }
    public var worktreeCount: Int { entries(in: .worktrees).count }

    public func entries(in group: Group) -> [Entry] { groups[group, default: []] }

    public init(scan: Scan) throws {
        try self.init(scan: scan, home: FileManager.default.homeDirectoryForCurrentUser.path)
    }

    init(scan: Scan, home: String) throws {
        try Task.checkCancellation()
        let report = scan.report
        var rows = [Entry]()
        var checkouts = Set<String>()

        func add(_ kind: Kind, _ path: String, _ status: String, _ size: Usage?, onlyIfOld: Bool = false) {
            let date = size == nil ? nil : scan.modifiedAt(path)
            let days = date.flatMap { Self.age($0, at: report.scannedAt) }
            if onlyIfOld && (days ?? 0) < Self.ageThresholdDays { return }
            // Never let a control character or bidi override disguise a target.
            let safe = path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
            rows.append(Entry(kind: kind, path: safe ? path : "Path hidden due to control characters",
                              status: status, usage: size, modifiedAt: date, ageDays: days,
                              canInspect: size != nil && safe))
        }

        for repo in report.repositories {
            try Task.checkCancellation()
            for tree in repo.worktrees {
                try Task.checkCancellation()
                let owns = tree.ownsCheckoutBytes && scan.folder(tree.path) != nil
                let ordinary = tree.status == "Main" || tree.status == "Linked"
                if owns && !tree.status.contains("Git metadata unavailable") { checkouts.insert(tree.path) }
                add(.worktree, tree.path, tree.status, owns ? tree.usage : nil, onlyIfOld: owns && ordinary)
            }
        }

        for device in report.simulators {
            try Task.checkCancellation()
            let measured = device.status != "Listed, no folder observed" && scan.folder(device.path) != nil
            let ordinary = device.status == "Runtime bundle observed" || device.status == "Runtime availability unknown"
            add(.simulator, device.path, device.status, measured ? device.usage : nil, onlyIfOld: measured && ordinary)
        }

        // A name such as "build" alone is weak evidence. Require an observed
        // checkout parent or a conventional developer directory hierarchy.
        for folder in report.developerFolders {
            try Task.checkCancellation()
            let path = folder.path
            guard let observed = scan.folder(path) else { continue }
            switch observed.kind {
            case "DerivedData" where path.hasSuffix("/Developer/Xcode/DerivedData"):
                add(.derivedData, path, "Verify project contents and keep any test evidence you need", observed.usage)
            case "Build output" where checkouts.contains((path as NSString).deletingLastPathComponent):
                add(.build, path, "Check the project’s build settings and any tracked files", observed.usage)
            case "Developer caches" where Self.cacheSuffixes.contains(where: path.hasSuffix):
                add(.cache, path, "Check for active tools and dependencies that need downloading", observed.usage)
            default: break
            }
        }

        // Special review is restricted to this user's exact default module
        // cache, also when the scanner indexed the Mac's Data volume directly.
        let cache = home + "/Library/Developer/Xcode/DerivedData/ModuleCache.noindex"
        for path in [cache, "/System/Volumes/Data" + cache] {
            if let folder = scan.folder(path) {
                add(.moduleCache, folder.path, "Rebuilding modules can slow the next build", folder.usage)
                break
            }
        }

        try rows.sort {
            try Task.checkCancellation()
            let left = $0.usage?.allocated ?? -1, right = $1.usage?.allocated ?? -1
            return left == right ? $0.path < $1.path : left > right
        }
        var grouped = [Group: [Entry]](), unknown = 0
        for row in rows {
            try Task.checkCancellation()
            grouped[row.kind.group, default: []].append(row)
            if row.usage == nil { unknown += 1 }
        }
        self.entries = rows
        self.groups = grouped
        self.unmeasuredCount = unknown
    }

    private static let cacheSuffixes = [
        "/Library/Caches/com.apple.dt.Xcode", "/Library/Caches/org.swift.swiftpm",
        "/Library/Caches/CocoaPods", "/Library/Developer/CoreSimulator/Caches"
    ]

    private static func age(_ modified: Date, at scanDate: Date) -> Int? {
        let interval = scanDate.timeIntervalSince(modified)
        guard interval >= 0 else { return nil }
        return Int(exactly: (interval / 86_400).rounded(.down))
    }
}
