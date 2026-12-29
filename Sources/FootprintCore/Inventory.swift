import Darwin
import Foundation

public struct Usage: Codable, Equatable, Sendable {
    public var logical: Int64
    public var allocated: Int64
    public init(logical: Int64, allocated: Int64) { self.logical = logical; self.allocated = allocated }
    public static let zero = Usage(logical: 0, allocated: 0)
    public static func + (a: Self, b: Self) -> Self {
        .init(logical: a.logical + b.logical, allocated: a.allocated + b.allocated)
    }
    public static func - (a: Self, b: Self) -> Self {
        .init(logical: a.logical - b.logical, allocated: a.allocated - b.allocated)
    }
    public static func += (a: inout Self, b: Self) { a = a + b }
}

public struct Volume: Codable, Equatable, Sendable {
    public let path: String
    public let capacity: Int64
    /// Legacy schema v1 key. Bytes available to a non-root user (f_bavail).
    public let free: Int64
    public var available: Int64 { free }
}

public struct Coverage: Codable, Equatable, Sendable {
    public var files = 0, folders = 0, skippedLinks = 0, duplicateLinks = 0
    public var skippedCloud = 0, skippedMounts = 0, unreadable = 0
    public var examples: [String] = []
}

private struct FileKey: Hashable {
    let device: dev_t
    let inode: ino_t
    init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
}

func canonical(_ input: String) -> String {
    // Resolve only the system's standard temporary-directory aliases.
    var path = URL(fileURLWithPath: (input as NSString).expandingTildeInPath,
                   isDirectory: true).standardizedFileURL.path
    for alias in ["/tmp", "/var", "/etc"] where path == alias || path.hasPrefix(alias + "/") {
        path = "/private" + path
    }
    return path
}

func descendant(_ path: String, of root: String) -> Bool {
    root == "/" ? path.hasPrefix("/") : path.hasPrefix(root + "/")
}

struct DirectoryEntry: Sendable {
    let usage: Usage
    let modifiedAt: Date
    let device: dev_t
    let inode: ino_t
}

struct Inventory {
    private(set) var roots: [String] = []
    private(set) var directories: [String: DirectoryEntry] = [:]
    private(set) var volumes: [Volume] = []
    private(set) var coverage = Coverage()
    private(set) var purgeable: PurgeableFiles?
    private(set) var posterSnapshots: [String: Usage] = [:]
    private var adjacency: [String: [String]] = [:]
    private(set) var deviceSets = Set<String>()
    private(set) var gitFiles = Set<String>()
    private var cloudPlaceholders = Set<String>()
    private var links = Set<FileKey>()
    private var devices = Set<dev_t>()
    private var visited = Set<FileKey>()

    func children(_ path: String) -> [String] { adjacency[path] ?? [] }
    func usage(_ path: String) -> Usage { directories[path]?.usage ?? .zero }

    /// Only reveal a directory we actually opened. Reject stale paths, including
    /// substituted ancestors. A Finder selection never authorizes a file operation.
    func canReveal(_ path: String) -> Bool {
        guard let expected = directories[path], expected.inode != 0,
              !path.utf8.contains(0), roots.contains(where: { $0 == path || descendant(path, of: $0) })
        else { return false }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        var fs = statfs()
        return fstat(fd, &info) == 0 && info.st_dev == expected.device && info.st_ino == expected.inode
            && info.st_flags & UInt32(SF_DATALESS) == 0 && fstatfs(fd, &fs) == 0
            && fs.f_flags & UInt32(MNT_LOCAL) != 0
    }

    private func openFile(_ path: String) -> Int32? {
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard !path.utf8.contains(0), !cloudPlaceholders.contains(path), name != "..",
              let expected = directories[parent] else { return nil }
        let dir = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        var current = stat()
        guard fstat(dir, &current) == 0, current.st_dev == expected.device,
              current.st_ino == expected.inode else { return nil }
        let fd = openat(dir, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_dev == expected.device,
              s.st_mode & S_IFMT == S_IFREG, s.st_flags & UInt32(SF_DATALESS) == 0
        else { close(fd); return nil }
        return fd
    }

    func containsFile(_ path: String) -> Bool {
        if path.hasSuffix("/.git") { return gitFiles.contains(path) }
        guard let fd = openFile(path) else { return false }
        close(fd)
        return true
    }

    func read(_ path: String, limit: Int = 1_048_576) -> Data? {
        guard let fd = openFile(path), limit >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    static func scan(roots inputs: [String], inspectPurgeable: Bool = false,
                     progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> Self {
        var result = Inventory()
        if inspectPurgeable { result.purgeable = PurgeableFiles() }
        // An explicit nested root can be a separately mounted volume. Check before pruning it.
        for root in Set(inputs.map(canonical)).sorted() {
            try Task.checkCancellation()
            if result.directories[root] != nil { continue }
            if try result.walk(root, parentDevice: nil, progress: progress) != nil {
                result.roots.append(root)
            }
        }
        result.links = []
        result.visited = []
        return result
    }

    private mutating func failed(_ path: String) {
        coverage.unreadable += 1
        if coverage.examples.count < 12 { coverage.examples.append(path) }
    }

    private mutating func walk(_ path: String, parentDevice: dev_t?,
                               progress: @Sendable (Int, Int) -> Void) throws -> Usage? {
        try Task.checkCancellation()
        guard !path.utf8.contains(0) else { failed(path); return nil }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { failed(path); return nil }
        guard let stream = fdopendir(fd) else { close(fd); failed(path); return nil }
        var pending: [String] = []
        var total = Usage.zero
        var own = stat()
        do {
            defer { closedir(stream) }
            guard fstat(fd, &own) == 0 else { failed(path); return nil }
            if own.st_flags & UInt32(SF_DATALESS) != 0 { coverage.skippedCloud += 1; return nil }
            if let parentDevice {
                if own.st_dev != parentDevice { coverage.skippedMounts += 1; return nil }
            } else {
                var volume = statfs()
                guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else {
                    coverage.skippedMounts += 1
                    return nil
                }
                if devices.insert(own.st_dev).inserted, let reading = Volume.measured(path: path, fs: volume) {
                    volumes.append(reading)
                }
            }
            guard visited.insert(FileKey(own)).inserted else { return nil }
            coverage.folders += 1
            if coverage.folders % 512 == 0 { progress(coverage.folders, coverage.files) }
            let prefix = path == "/" ? "/" : path + "/"
            let isPoster = prefix.contains("/PRBPosterExtensionDataStore/")
            while true {
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { failed(path) }
                    break
                }
                try Task.checkCancellation()
                let n = Int(entry.pointee.d_namlen)
                guard let name = withUnsafeBytes(of: &entry.pointee.d_name, {
                    String(bytes: $0.prefix(n), encoding: .utf8)
                }) else { failed(path); continue }
                if name == "." || name == ".." { continue }
                var meta = stat()
                guard fstatat(fd, name, &meta, AT_SYMLINK_NOFOLLOW) == 0 else {
                    failed(prefix + name)
                    continue
                }
                if meta.st_flags & UInt32(SF_DATALESS) != 0 {
                    coverage.skippedCloud += 1
                    if meta.st_mode & S_IFMT == S_IFREG { cloudPlaceholders.insert(prefix + name) }
                    continue
                }
                switch meta.st_mode & S_IFMT {
                case S_IFDIR:
                    if meta.st_dev != own.st_dev { coverage.skippedMounts += 1 }
                    else { pending.append(prefix + name) }
                case S_IFREG:
                    if name == "device_set.plist" { deviceSets.insert(path) }
                    if name == "baselines-v1.json" {
                        let owned = canonical(History().directory.path)
                        if path == owned || path == "/System/Volumes/Data" + owned { continue }
                    }
                    if name == ".git" { gitFiles.insert(prefix + name) }
                    if meta.st_nlink > 1 && !links.insert(FileKey(meta)).inserted {
                        coverage.duplicateLinks += 1
                        continue
                    }
                    let size = Usage(logical: meta.st_size, allocated: meta.st_blocks * 512)
                    if purgeable != nil {
                        let flags = PurgeableFiles.flags(at: fd, name: name, inode: meta.st_ino)
                        purgeable?.add(flags: flags, allocated: size.allocated)
                    }
                    coverage.files += 1
                    if coverage.files % 4096 == 0 { progress(coverage.folders, coverage.files) }
                    total += size
                    if isPoster && name.lowercased().hasSuffix(".atx") {
                        posterSnapshots[path, default: .zero] += size
                    }
                case S_IFLNK: coverage.skippedLinks += 1
                default: break
                }
            }
        }
        // Parent descriptor is closed before descending. Deep hierarchies cannot exhaust open files.
        try pending.sort {
            try Task.checkCancellation()
            return $0 < $1
        }
        for child in pending {
            if let usage = try walk(child, parentDevice: own.st_dev, progress: progress) {
                adjacency[path, default: []].append(child)
                total += usage
            }
        }
        directories[path] = DirectoryEntry(usage: total, modifiedAt: Date(timeIntervalSince1970:
            Double(own.st_mtimespec.tv_sec) + Double(own.st_mtimespec.tv_nsec) / 1e9),
            device: own.st_dev, inode: own.st_ino)
        return total
    }
}

extension Inventory {
    static func example(root: String, sizes: [String: Usage]) -> Self {
        var inv = Inventory()
        inv.roots = [root]
        let sampleDate = Date().addingTimeInterval(-120 * 86_400)
        inv.directories = sizes.mapValues { DirectoryEntry(usage: $0, modifiedAt: sampleDate, device: 0, inode: 0) }
        inv.volumes = [DiskReading.example.volume]
        inv.coverage.folders = sizes.count
        inv.coverage.files = 84_216
        for path in sizes.keys.sorted() where path != root {
            inv.adjacency[(path as NSString).deletingLastPathComponent, default: []].append(path)
        }
        return inv
    }
}
