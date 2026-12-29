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
    private let filename = "baselines-v1.json"
    private let byteLimit = 16 * 1_024 * 1_024
    private let recordLimit = 8

    public init() {
        self.init(directory: URL.applicationSupportDirectory.appending(path: "BuildFootprint", directoryHint: .isDirectory))
    }

    init(directory: URL) { self.directory = directory }

    public func load() throws -> [Baseline] {
        try Task.checkCancellation()
        guard let folder = try openDirectory(create: false) else { return [] }
        defer { close(folder) }
        return try load(from: folder)
    }

    public func record(_ scan: Scan) throws -> Scan {
        try Task.checkCancellation()
        guard !scan.report.roots.isEmpty else { return scan }
        guard let folder = try openDirectory(create: true) else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(folder) }
        // Serialize CLI and app writers without waiting indefinitely on another process.
        for attempt in 0...50 {
            try Task.checkCancellation()
            if flock(folder, LOCK_EX | LOCK_NB) == 0 { break }
            guard errno == EWOULDBLOCK, attempt < 50 else { throw posixError() }
            usleep(10_000)
        }
        var history = try load(from: folder)
        let result = scan.comparing(with: history.first(where: { $0.roots == scan.report.roots }))
        history.insert(scan.baseline, at: 0)
        try Task.checkCancellation()
        let data = try JSONEncoder().encode(Array(history.prefix(recordLimit)))
        guard data.count <= byteLimit else { throw POSIXError(.EFBIG) }
        try save(data, in: folder)
        return result
    }

    // Create missing components relative to verified descriptors. Never follow a link
    // even when a parent is replaced between opening the directory and saving.
    private func openDirectory(create: Bool) throws -> Int32? {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var folder = open("/", flags)
        guard folder >= 0 else { throw posixError() }
        defer { if folder >= 0 { close(folder) } }
        for part in canonical(directory.path).split(separator: "/") {
            try Task.checkCancellation()
            let name = String(part)
            var next = openat(folder, name, flags)
            if next < 0, errno == ENOENT {
                guard create else { return nil }
                guard mkdirat(folder, name, 0o700) == 0 || errno == EEXIST else { throw posixError() }
                next = openat(folder, name, flags)
            }
            guard next >= 0 else { throw posixError() }
            close(folder)
            folder = next
        }
        _ = try privateMetadata(folder)
        let result = folder
        folder = -1
        return result
    }

    private func privateMetadata(_ fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posixError() }
        guard info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              info.st_flags & UInt32(SF_DATALESS) == 0 else { throw POSIXError(.EACCES) }
        return info
    }

    private func load(from folder: Int32) throws -> [Baseline] {
        try Task.checkCancellation()
        let fd = openat(folder, filename, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return [] }
        guard fd >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: fd)
        defer { try? handle.close() }
        let info = try privateMetadata(fd)
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_size > 0,
              info.st_size <= byteLimit else { throw CocoaError(.fileReadCorruptFile) }
        let data = try handle.read(upToCount: Int(info.st_size) + 1)
        guard let data, data.count == info.st_size else { throw CocoaError(.fileReadCorruptFile) }
        try Task.checkCancellation()
        let records = try JSONDecoder().decode([Baseline].self, from: data)
        // Negative sizes could overflow the signed difference used for comparisons.
        func valid(_ size: Usage) -> Bool { size.logical >= 0 && size.allocated >= 0 }
        guard records.count <= recordLimit,
              records.allSatisfy({ valid($0.total) && $0.sizes.values.allSatisfy(valid) })
        else { throw CocoaError(.fileReadCorruptFile) }
        try Task.checkCancellation()
        return records
    }

    private func save(_ data: Data, in folder: Int32) throws {
        try Task.checkCancellation()
        let name = ".\(UUID().uuidString).tmp"
        let fd = openat(folder, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw posixError() }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
            try Task.checkCancellation()
            guard renameat(folder, name, folder, filename) == 0 else { throw posixError() }
        } catch {
            unlinkat(folder, name, 0)
            throw error
        }
    }

    private func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
