import Darwin
import Foundation

public struct Baseline: Codable, Sendable, Equatable {
    public let date: Date
    public let roots: [String]
    public let total: Usage
    public let sizes: [String: Usage]
}

/// Opt in to saving path and size baselines. Never stores file contents or Git refs.
public struct History: Sendable {
    let directory: URL
    public init() {
        self.init(directory: URL.applicationSupportDirectory.appending(path: "BuildFootprint", directoryHint: .isDirectory))
    }

    init(directory: URL) { self.directory = directory }
    private var file: URL { directory.appending(path: "baselines-v1.json") }

    public func load() throws -> [Baseline] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let data = try Data(contentsOf: file)
        return try JSONDecoder().decode([Baseline].self, from: data)
    }

    public func record(_ scan: Scan) throws -> Scan {
        try Task.checkCancellation()
        guard !scan.report.roots.isEmpty else { return scan }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = open(canonical(directory.path), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard lock >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { flock(lock, LOCK_UN) }
        var history = try load()
        let result = scan.comparing(with: history.first(where: { $0.roots == scan.report.roots }))
        history.insert(scan.baseline, at: 0)
        let data = try JSONEncoder().encode(Array(history.prefix(8)))
        try Task.checkCancellation()
        try data.write(to: file, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return result
    }
}
