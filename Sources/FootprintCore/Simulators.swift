import Foundation

/// One observed container. A bundle and its data can have different container UUIDs.
/// Shared groups get their own rows, never a charge against every member app.
public struct SimulatorApp: Codable, Sendable, Equatable {
    public let identifier: String
    public let path: String
    public let usage: Usage
    public let kind: String
}

public struct SimulatorDevice: Codable, Sendable, Equatable {
    public let name: String
    public let udid: String
    public let runtime: String?
    public let path: String
    public let status: String
    public let usage: Usage
    public let categories: [String: Usage]
    public let apps: [SimulatorApp]

    public var posterStore: Usage {
        categories["Poster snapshots", default: .zero] + categories["Other poster data", default: .zero]
    }
}

/// Reads metadata in the existing inventory. Never starts CoreSimulator or executes simctl.
enum SimulatorInspector {
    private typealias Plist = [String: Any]
    private static let posterPaths = ["Library/Application Support/PRBPosterExtensionDataStore",
                                      "Library/PRBPosterExtensionDataStore"]

    private static func plist(_ path: String, in inventory: Inventory) -> Plist? {
        guard let data = inventory.read(path) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? Plist
    }

    private struct Registration {
        var name: String?
        var runtime: String?
        var unavailable = false
    }

    /// DefaultDevices lists only defaults. A folder missing there can still be a valid
    /// custom device. Only canonical UUIDs from a registry can supply a missing path.
    private static func registrations(_ set: Plist) throws -> [String: Registration] {
        var result = [String: Registration]()
        func register(_ rawID: Any?, runtime: String? = nil, metadata: Plist = [:]) throws {
            try Task.checkCancellation()
            guard let string = rawID as? String, let id = UUID(uuidString: string)?.uuidString else { return }
            var entry = result[id, default: Registration()]
            entry.runtime = metadata["runtime"] as? String ?? runtime ?? entry.runtime
            entry.name = metadata["name"] as? String ?? entry.name
            entry.unavailable = entry.unavailable || unavailable(metadata)
            result[id] = entry
        }
        if let defaults = set["DefaultDevices"] as? Plist {
            for (runtime, types) in defaults {
                if let types = types as? Plist {
                    for id in types.values { try register(id, runtime: runtime) }
                }
            }
        }
        if let pairs = set["DevicePairs"] as? Plist {
            for case let pair as Plist in pairs.values {
                try register(pair["companion"])
                try register(pair["gizmo"])
            }
        }
        if let devices = set["Devices"] as? Plist {
            for (id, metadata) in devices { try register(id, metadata: metadata as? Plist ?? [:]) }
        } else if let devices = set["Devices"] as? [Plist] {
            for device in devices { try register(device["UDID"] ?? device["udid"], metadata: device) }
        }
        return result
    }

    private static func unavailable(_ metadata: Plist) -> Bool {
        (metadata["isAvailable"] as? Bool) == false ||
            !(metadata["availabilityError"] as? String ?? "").isEmpty
    }

    static func inspect(_ inventory: Inventory, index supplied: Scanner.Index? = nil) throws -> [SimulatorDevice] {
        try Task.checkCancellation()
        let index = try supplied ?? Scanner.Index(inventory)
        let deviceSets = index.deviceSets
        var directDevices = [String]()
        // A selected root can itself be a device folder or a custom device set.
        for path in inventory.roots {
            try Task.checkCancellation()
            let parent = (path as NSString).deletingLastPathComponent
            if parent.hasSuffix("/CoreSimulator/Devices"), inventory.directories[parent] == nil {
                directDevices.append(path)
            } else if !deviceSets.contains(path) && inventory.containsFile(path + "/device.plist") {
                directDevices.append(path)
            }
        }
        if deviceSets.isEmpty && directDevices.isEmpty { return [] }

        var runtimes = [String: Bool]()
        for path in index.runtimeBundles {
            try Task.checkCancellation()
            if let info = plist(path + "/Contents/Info.plist", in: inventory),
               let id = info["CFBundleIdentifier"] as? String {
                runtimes[id] = (runtimes[id] ?? false) || !unavailable(info)
            }
        }

        // Group once. A single simulator can keep thousands of snapshot directories.
        var snapshots = [String: Usage]()
        for (directory, amount) in inventory.posterSnapshots {
            try Task.checkCancellation()
            let folder = directory + "/"
            for store in posterPaths {
                if let suffix = folder.range(of: "/data/" + store + "/") {
                    snapshots[String(folder[..<suffix.lowerBound]), default: .zero] += amount
                    break
                }
            }
        }

        var result = [SimulatorDevice]()
        for set in deviceSets {
            try Task.checkCancellation()
            var entries = try registrations(plist(set + "/device_set.plist", in: inventory) ?? [:])
            for path in inventory.children(set) {
                try Task.checkCancellation()
                let id = (path as NSString).lastPathComponent.uppercased()
                let registry = entries.removeValue(forKey: id)
                result.append(try device(path, registry: registry, runtimes: runtimes,
                                         snapshots: snapshots[path, default: .zero], in: inventory))
            }
            for (id, record) in entries {
                try Task.checkCancellation()
                result.append(SimulatorDevice(
                    name: record.name ?? "Registry entry", udid: id, runtime: record.runtime,
                    path: set + "/" + id, status: "Listed, no folder observed",
                    usage: .zero, categories: [:], apps: []
                ))
            }
        }
        for path in directDevices {
            try Task.checkCancellation()
            result.append(try device(path, registry: nil, runtimes: runtimes,
                                     snapshots: snapshots[path, default: .zero], in: inventory))
        }
        try result.sort {
            try Task.checkCancellation()
            if $0.usage.allocated != $1.usage.allocated { return $0.usage.allocated > $1.usage.allocated }
            return $0.path < $1.path
        }
        return result
    }

    private static func device(
        _ path: String, registry: Registration?, runtimes: [String: Bool],
        snapshots: Usage, in inventory: Inventory
    ) throws -> SimulatorDevice {
        let id = (path as NSString).lastPathComponent
        let metadata = plist(path + "/device.plist", in: inventory) ?? [:]
        let declared = (metadata["UDID"] ?? metadata["udid"]) as? String
        let runtime = metadata["runtime"] as? String ?? registry?.runtime
        let status: String
        if let declared, declared.uppercased() != id.uppercased() {
            status = "Folder and device ID differ"
        } else if metadata.isEmpty && registry == nil {
            status = "Unmatched folder"
        } else if unavailable(metadata) || registry?.unavailable == true ||
                    runtime.flatMap({ runtimes[$0] }) == false {
            status = "Reported unavailable"
        } else if let runtime, runtimes[runtime] == true {
            status = "Runtime bundle observed"
        } else {
            // A runtime may live on another volume or outside the scan.
            status = "Runtime availability unknown"
        }

        let data = path + "/data"
        let usage = inventory.usage(path)
        let apps = try containers(data, in: inventory)
        var categories = [String: Usage]()
        func sum(_ paths: [String]) -> Usage {
            paths.reduce(.zero) { $0 + inventory.usage(data + "/" + $1) }
        }
        for kind in containerKinds {
            categories[kind.label, default: .zero] += sum([kind.relative])
        }
        categories["Poster snapshots"] = snapshots
        categories["Other poster data"] = sum(posterPaths) - snapshots
        categories["Other wallpaper"] = sum(["Library/Wallpaper", "Library/Wallpapers",
                                             "Library/SpringBoard/Wallpaper", "Library/Application Support/Wallpaper"])
        categories["Logs"] = sum(["Library/Logs", "var/log", "var/db/diagnostics", "var/db/uuidtext",
                                  "private/var/log", "private/var/db/diagnostics", "private/var/db/uuidtext"])
        categories["Runtime assets"] = sum(["private/var/MobileAsset", "var/MobileAsset"])
        let symbols = sum(["Library/Caches/com.apple.coresymbolicationd",
                           "Library/Caches/com.apple.dt.Xcode", "Library/Caches/com.apple.DeveloperTools"])
        categories["Developer caches"] = symbols + sum(["Library/Developer/Caches", "Library/Developer/CoreSimulator/Caches"])
        categories["Other caches"] = sum(["Library/Caches"]) - symbols
        // Device metadata, files at the root, inaccessible layouts and new OS-specific
        // directories keep their own remainder. The app rows are drill-downs, not extra bytes.
        categories["Unclassified"] = usage - categories.values.reduce(.zero, +)
        return SimulatorDevice(
            name: metadata["name"] as? String ?? registry?.name ?? "Unnamed simulator",
            udid: id, runtime: runtime, path: path, status: status, usage: usage,
            categories: categories, apps: apps
        )
    }

    private static let containerKinds: [(relative: String, label: String)] = [
        ("Containers/Bundle/Application", "App bundles"),
        ("Containers/Data/Application", "App data"),
        ("Containers/Data/PluginKitPlugin", "Extension data"),
        ("Containers/Data/ExtensionKitExtension", "Extension data"),
        ("Containers/Shared", "Shared containers")
    ]

    private static func containers(_ data: String, in inventory: Inventory) throws -> [SimulatorApp] {
        var apps = [SimulatorApp]()
        for kind in containerKinds {
            let base = data + "/" + kind.relative
            let roots = kind.label == "Shared containers" ? inventory.children(base) : [base]
            for root in roots {
                try Task.checkCancellation()
                for path in inventory.children(root) {
                    try Task.checkCancellation()
                    var identifier: String?
                    // The inventory already lists children in path order. The bundle
                    // Info.plist is authoritative, so read container metadata only on fallback.
                    if kind.label == "App bundles",
                       let app = inventory.children(path).first(where: { $0.hasSuffix(".app") }) {
                        identifier = plist(app + "/Info.plist", in: inventory)?["CFBundleIdentifier"] as? String
                    }
                    if identifier == nil {
                        let metadata = plist(path + "/.com.apple.mobile_container_manager.metadata.plist", in: inventory)
                        identifier = metadata?["MCMMetadataIdentifier"] as? String
                    }
                    apps.append(SimulatorApp(
                        identifier: identifier ?? "Unknown container",
                        path: path, usage: inventory.usage(path), kind: kind.label
                    ))
                }
            }
        }
        try apps.sort {
            try Task.checkCancellation()
            if $0.usage.allocated != $1.usage.allocated { return $0.usage.allocated > $1.usage.allocated }
            return $0.path < $1.path
        }
        return apps
    }
}
