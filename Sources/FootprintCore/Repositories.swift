import Foundation

/// Byte totals for checkouts exclude their common Git metadata and any nested repositories.
public struct WorkingTree: Codable, Equatable, Sendable {
    public let path: String
    public let branch: String?
    public let status: String
    public let usage: Usage

    public init(path: String, branch: String?, status: String, usage: Usage) {
        self.path = path
        self.branch = branch
        self.status = status
        self.usage = usage
    }
}

public struct Repository: Codable, Equatable, Sendable {
    public let path: String
    public let commonDirectory: String
    public let shared: Usage
    public let worktrees: [WorkingTree]

    public init(path: String, commonDirectory: String, shared: Usage, worktrees: [WorkingTree]) {
        self.path = path
        self.commonDirectory = commonDirectory
        self.shared = shared
        self.worktrees = worktrees
    }
}

/// Reads local Git files only. Never runs Git, resolves a remote, or refreshes the index.
enum RepositoryInspector {
    private struct Checkout {
        let path: String
        let admin: String
        let status: String
        let measured: Bool
    }

    static func inspect(_ inventory: Inventory, index supplied: Scanner.Index? = nil) throws -> [Repository] {
        try Task.checkCancellation()
        let index = try supplied ?? Scanner.Index(inventory)
        var stores = Set<String>()
        var heads = [String: String]()
        var checkouts: [String: [String]] = [:]  // administrative directory -> .git file owners
        var linked: [String: Set<String>] = [:]  // common directory -> worktree registrations

        func line(_ file: String) -> String? {
            guard let data = inventory.read(file, limit: 16_384),
                  let text = String(data: data, encoding: .utf8) else { return nil }
            let value = text.trimmingCharacters(in: .newlines)
            guard !value.isEmpty, value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return value
        }

        func target(_ value: String, in directory: String) -> String {
            let path = resolve(value, in: directory)
            return indexedPath(path) { candidate in
                inventory.directories[candidate] != nil ||
                (candidate.hasSuffix("/.git") && inventory.directories[parent(candidate)] != nil)
            }
        }

        // A .git folder with an objects subfolder is one candidate. An objects
        // folder can also identify a bare store or submodule metadata directory.
        for base in index.gitCandidates {
            try Task.checkCancellation()
            let path = base + "/HEAD"
            if let head = line(path) {
                heads[base] = head
                stores.insert(base)
            } else if inventory.containsFile(path) {
                // Keep an empty, invalid or oversized HEAD visible as unavailable.
                stores.insert(base)
            }
        }
        for marker in inventory.gitFiles {
            try Task.checkCancellation()
            guard let pointer = line(marker), pointer.hasPrefix("gitdir: ") else { continue }
            let location = String(pointer.dropFirst("gitdir: ".count))
            guard !location.isEmpty else { continue }
            let path = parent(marker)
            let admin = target(location, in: path)
            checkouts[admin, default: []].append(path)
        }

        // A .git pointer can lead to a store outside the selected roots. Keep the observed
        // checkout, but never expand the scan or charge an arbitrary directory as a Git store.
        var groups = stores
        for admin in checkouts.keys {
            try Task.checkCancellation()
            if let relative = line(admin + "/commondir") {
                let base = target(relative, in: admin)
                groups.insert(base)
                linked[base, default: []].insert(admin)
            } else if parent(admin).hasSuffix("/worktrees"), !stores.contains(admin) {
                let base = parent(parent(admin))
                groups.insert(base)
                linked[base, default: []].insert(admin)
            } else {
                groups.insert(admin)
            }
        }
        for base in stores {
            try Task.checkCancellation()
            for admin in inventory.children(base + "/worktrees") {
                try Task.checkCancellation()
                // Ignore unrelated directories. A stale registration can still have a HEAD.
                if inventory.containsFile(admin + "/gitdir") || inventory.containsFile(admin + "/HEAD") {
                    linked[base, default: []].insert(admin)
                }
            }
        }

        var members: [String: [Checkout]] = [:]
        var owners: [String: String] = [:]
        var measured = stores
        let orderedGroups = try groups.sorted {
            try Task.checkCancellation()
            return $0 < $1
        }
        for base in orderedGroups {
            try Task.checkCancellation()
            var trees: [Checkout] = []
            var main = checkouts[base, default: []].sorted()
            if base.hasSuffix("/.git"), stores.contains(base), !isBare(base, inventory) {
                main.insert(parent(base), at: 0)
            }
            owners[base] = main.first ?? base
            for path in main {
                try Task.checkCancellation()
                let covered = inventory.directories[path] != nil
                let note = !covered ? "Main checkout not scanned" :
                    (stores.contains(base) ? "Main" : "Git metadata unavailable")
                trees.append(.init(path: path, admin: base, status: note, measured: covered))
                if covered { measured.insert(path) }
            }
            let registrations = try linked[base, default: []].sorted {
                try Task.checkCancellation()
                return $0 < $1
            }
            for admin in registrations {
                try Task.checkCancellation()
                let pointer = line(admin + "/gitdir").map { target($0, in: admin) }
                let registered = pointer.flatMap { $0.hasSuffix("/.git") ? parent($0) : nil }
                let actual = checkouts[admin, default: []].sorted()
                if actual.isEmpty {
                    // A registration alone is not evidence that an existing folder belongs
                    // to this repository. Leave that folder's bytes unassigned.
                    let status: String
                    if let path = registered {
                        if inventory.directories[path] != nil {
                            status = "Registration mismatch"
                        } else if inventory.roots.contains(where: { descendant(path, of: $0) }) {
                            status = "Missing or unreadable"
                        } else {
                            status = "Outside scan"
                        }
                    } else {
                        status = "Registration path unknown"
                    }
                    trees.append(.init(path: registered ?? admin, admin: admin, status: status, measured: false))
                }
                for path in actual {
                    try Task.checkCancellation()
                    let status: String
                    if !stores.contains(base) { status = "Linked · Git metadata unavailable" }
                    else if registered == nil { status = "Linked · Registration unavailable" }
                    else if registered != path { status = "Linked · Moved or copied" }
                    else { status = "Linked" }
                    trees.append(.init(path: path, admin: admin, status: status, measured: true))
                    measured.insert(path)
                }
            }
            members[base] = trees
        }

        // Subtract only each boundary's closest nested boundaries. A submodule's Git store
        // lives inside the parent's .git while its checkout lives inside the working directory.
        var sizes = Dictionary<String, Usage>(minimumCapacity: measured.count)
        for path in measured {
            try Task.checkCancellation()
            sizes[path] = inventory.usage(path)
        }
        let roots = Set(inventory.roots)
        for path in measured {
            try Task.checkCancellation()
            var cursor = path
            while cursor != "/", !roots.contains(cursor) {
                cursor = parent(cursor)
                if let total = sizes[cursor] {
                    sizes[cursor] = total - inventory.usage(path)
                    break
                }
            }
        }

        var assigned = stores
        return try orderedGroups.map { base in
            try Task.checkCancellation()
            let trees = try members[base, default: []].map { tree in
                try Task.checkCancellation()
                var status = tree.status
                if inventory.containsFile(tree.admin + "/locked") { status += " · Locked" }
                let head = stores.contains(tree.admin) ? heads[tree.admin] : line(tree.admin + "/HEAD")
                let branch: String?
                if let head, head.hasPrefix("ref: refs/heads/") {
                    branch = String(head.dropFirst("ref: refs/heads/".count))
                } else {
                    branch = nil
                    if let head, [40, 64].contains(head.count), head.allSatisfy(\.isHexDigit) {
                        status += " · Detached HEAD"
                    } else {
                        status += " · HEAD unavailable"
                    }
                }
                let ownsBytes = tree.measured && assigned.insert(tree.path).inserted
                if tree.measured && !ownsBytes { status += " · Shared path" }
                return WorkingTree(path: tree.path, branch: branch, status: status,
                                   usage: ownsBytes ? sizes[tree.path] ?? .zero : .zero)
            }
            return Repository(path: owners[base] ?? base, commonDirectory: base,
                              shared: stores.contains(base) ? sizes[base] ?? .zero : .zero,
                              worktrees: trees)
        }.sorted {
            try Task.checkCancellation()
            return ($0.path, $0.commonDirectory) < ($1.path, $1.commonDirectory)
        }
    }

    // An all-volumes scan indexes the writable Data volume, whereas Git normally
    // records its public path. Prefer spelling that actually occurs in the inventory.
    static func indexedPath(_ path: String, contains: (String) -> Bool) -> String {
        if contains(path) { return path }
        let data = "/System/Volumes/Data"
        let alias = path.hasPrefix(data + "/") ? String(path.dropFirst(data.count)) : data + path
        return contains(alias) ? alias : path
    }

    private static func parent(_ path: String) -> String {
        (path as NSString).deletingLastPathComponent
    }

    // Normalize relative Git links lexically. Filesystem-based path resolution could
    // otherwise traverse a symlink outside the scan roots.
    private static func resolve(_ path: String, in directory: String) -> String {
        var parts: [Substring] = path.hasPrefix("/") ? [] : directory.split(separator: "/")
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": _ = parts.popLast()
            default: parts.append(part)
            }
        }
        let prefix = parts.first.map { ["tmp", "var", "etc"].contains($0) } == true ? "/private/" : "/"
        return prefix + parts.joined(separator: "/")
    }

    private static func isBare(_ base: String, _ inventory: Inventory) -> Bool {
        guard let data = inventory.read(base + "/config", limit: 65_536),
              let config = String(data: data, encoding: .utf8) else { return false }
        var core = false
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces).lowercased()
            if line.hasPrefix("[") { core = line == "[core]" }
            if core, line.split(separator: "=").map({ $0.trimmingCharacters(in: .whitespaces) }) == ["bare", "true"] {
                return true
            }
        }
        return false
    }
}
