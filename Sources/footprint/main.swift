import Darwin
import Foundation
import FootprintCore

let help = """
Usage
  footprint [--json | --redacted] [--history] [--limit N] [--] [FOLDER ...]
  footprint --all-local [--history] [--json | --redacted]
  footprint --demo [--json | --redacted]
  footprint --help

With no folders, scan the home directory and shared developer storage.
--all-local  Scan the Mac Data volume and visible mounted local volumes.
--history    Save up to eight private path and size baselines, even with --redacted.
--json       Emit a private, versioned report including paths and names.
--redacted   Emit aggregate JSON only. No paths, names, IDs or timestamps.
--limit N    Limit each folder list in the text output (default 12).
--demo       Use only synthetic data. No scanning or saved history.

Scanning does not clean files, launch simulators, or contact a remote.
Press Control-C to interrupt. macOS may request access to selected folders.
"""

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func bytes(_ value: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}

// Prevent arbitrary filenames or metadata from injecting ANSI sequences into terminal output.
func safe(_ s: String) -> String {
    s.unicodeScalars.map {
        CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl ? "�" : String($0)
    }.joined()
}

func describe(_ r: Report, limit: Int) {
    func line(_ text: String) { print(safe(text)) }
    line("BuildFootprint   \(bytes(r.total.allocated)) allocated · \(bytes(r.total.logical)) logical")
    if let delta = r.delta {
        line("Change since previous scan   \(delta.allocated >= 0 ? "+" : "")\(bytes(delta.allocated))")
        print("Folder changes compare tracked paths present in both scans. Parent totals overlap.")
        for item in r.changes.prefix(limit) {
            let n = item.delta.allocated
            line("  \(n >= 0 ? "+" : "")\(bytes(n))  \(item.path)")
        }
    }
    for v in r.volumes { line("\(v.path)   \(bytes(v.available)) available of \(bytes(v.capacity))") }
    let c = r.coverage
    line("\(c.folders) folders · \(c.files) files · \(c.unreadable) unreadable or changed")
    line("Skipped \(c.skippedLinks) symlinks, \(c.duplicateLinks) extra hard links, \(c.skippedCloud) placeholders, \(c.skippedMounts) mounts")
    for issue in c.examples { line("  Could not measure  \(issue)") }
    for (label, list) in [("Largest folders", r.largest), ("Developer storage", r.developerFolders)] {
        print("\n" + label)
        for f in list.prefix(limit) {
            line("  \(bytes(f.usage.allocated))  \(f.kind)  \(f.path)   \(f.caution)")
        }
    }
    print("\nGit worktrees")
    for repo in r.repositories {
        line("\(repo.path)   shared \(bytes(repo.shared.allocated))  \(repo.commonDirectory)")
        for t in repo.worktrees {
            line("  \(bytes(t.usage.allocated))  \(t.status)  \(t.branch ?? "—")  \(t.path)")
        }
    }
    print("\nSimulators")
    for sim in r.simulators {
        line("\(sim.name)   \(sim.runtime ?? "Unknown runtime") · \(sim.status) · \(bytes(sim.usage.allocated))")
        line("  \(sim.path)")
        for key in sim.categories.keys.sorted() {
            if let u = sim.categories[key], u != .zero { line("  \(key)   \(bytes(u.allocated))") }
        }
        for app in sim.apps {
            line("    \(app.identifier)  \(app.kind)  \(bytes(app.usage.allocated))  \(app.path)")
        }
    }
    print("\nFolder rows overlap. APFS clones can share blocks. Sizes do not predict recoverable space.")
}

var roots: [String] = []
var json = false, redacted = false, demo = false, all = false, history = false, literal = false
var limit = 12
var args = CommandLine.arguments.dropFirst().makeIterator()
while let arg = args.next() {
    if literal { roots.append(arg); continue }
    switch arg {
    case "-h", "--help": print(help); exit(0)
    case "--": literal = true
    case "--json": json = true
    case "--redacted": redacted = true
    case "--history": history = true
    case "--all-local": all = true
    case "--demo": demo = true
    case "--limit":
        guard let raw = args.next(), let count = Int(raw), (1...200).contains(count) else {
            fail("Choose a limit from 1 to 200.")
        }
        limit = count
    default:
        if arg.hasPrefix("-") || arg.isEmpty { fail("Unknown option. See footprint --help.") }
        roots.append(arg)
    }
}
if demo && (history || all || !roots.isEmpty) { fail("Demo mode cannot scan folders or write history.") }
if all && !roots.isEmpty { fail("Choose --all-local or specific folders.") }
do {
    var scan = try demo ? Demo.makeScan() : Scanner.scan(roots: all ? Scanner.localRoots : (roots.isEmpty ? Scanner.defaultRoots : roots))
    if history { scan = try History().record(scan) }
    if json || redacted {
        try FileHandle.standardOutput.write(contentsOf: scan.report.json(redacted: redacted) + Data([10]))
    } else {
        if demo { print("Synthetic example") }
        describe(scan.report, limit: limit)
    }
    if scan.report.roots.isEmpty { fail("No readable local roots.", code: 1) }
} catch {
    fail("Could not complete scan, history update or output. Check access and available disk space.", code: 1)
}
