import FootprintCore
import SwiftUI

private func ram(_ value: Int64?) -> String {
    guard let value else { return "Unavailable" }
    if value == 0 { return "0 B" }
    let gib = value >= 1 << 30
    let n = Double(value) / Double(gib ? 1 << 30 : 1 << 20)
    return n.formatted(.number.precision(.fractionLength(0...2))) + (gib ? " GiB" : " MiB")
}

private func amount(_ value: Int64?) -> String { value.map(bytes) ?? "Unavailable" }

struct SystemDashboard: View {
    @Environment(ExplorerModel.self) private var model
    @State private var selection = ""
    @State private var expanded = false
    @State private var confirming = false
    private var monitor: SystemMonitor { model.monitor }
    private var pressure: Pressure { model.demo ? .normal : monitor.pressure }

    var body: some View {
        let snapshot = model.demo ? SystemSnapshot.example : monitor.current
        let disk = snapshot?.disks.first { $0.volume.path == selection } ?? snapshot?.disks.first
        HStack {
            if model.demo {
                Label("Fictional readings · No access required", systemImage: "sparkles")
            } else if let snapshot {
                Label("System check · \(snapshot.sampledAt.formatted(date: .omitted, time: .standard))",
                      systemImage: "clock")
            }
            Spacer()
            if let snapshot, snapshot.disks.count > 1 {
                Picker("Volume", selection: Binding(get: { disk?.volume.path ?? "" }, set: { selection = $0 })) {
                    ForEach(snapshot.disks, id: \.volume.path) { item in
                        Text(item.volume.path).tag(item.volume.path)
                    }
                }.frame(maxWidth: 215)
            }
            if monitor.refreshing { ProgressView().controlSize(.small) }
            Button(model.demo ? "Check this Mac" : "Refresh readings", systemImage: "gauge.with.dots.needle.50percent") {
                model.refreshSystem()
            }
            .disabled(model.work != nil || monitor.refreshing || model.releasing)
            .help("Read RAM and disk counters without scanning folders")
        }
        .font(.callout).foregroundStyle(.secondary)
        if let snapshot {
            HStack(alignment: .top, spacing: 14) {
                diskCard(disk)
                memoryCard(snapshot.memory)
            }
            if snapshot.unavailable > 0 {
                Label("Couldn’t read \(snapshot.unavailable) volume(s). Check access or reconnect the drive.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            HStack {
                Button(expanded ? "Hide system details" : "Show system details",
                       systemImage: expanded ? "chevron.up" : "chevron.down") { expanded.toggle() }
                    .buttonStyle(.link)
                Spacer()
                if !model.demo {
                    Button("Activity Monitor", systemImage: "waveform.path.ecg") {
                        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor")
                        else { model.errorMessage = "Activity Monitor is unavailable."; return }
                        NSWorkspace.shared.openApplication(at: url, configuration: .init())
                    }
                    if model.scan != nil {
                        Button("Release scan memory…") { confirming = true }
                            .disabled(!model.canRelease)
                            .alert("Release this scan from memory?", isPresented: $confirming) {
                                Button("Cancel", role: .cancel) {}
                                Button("Release scan memory") { model.releaseScan() }
                            } message: {
                                Text("BuildFootprint will close the folder index, current results and unsaved comparison. Rescan to rebuild them. Saved history, files, other apps and system caches stay untouched. The app will compare memory readings before and after. RAM use can stay the same or increase.")
                            }
                    }
                }
            }
            if expanded { details(snapshot.memory, disk: disk) }
            if pressure == .warning || pressure == .critical {
                Label("Memory pressure is elevated. Check the Memory tab in Activity Monitor before starting another build.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let result = model.release {
                Panel(name: "Scan closed", icon: "checkmark.circle") {
                    LabeledContent("BuildFootprint footprint",
                                   value: "\(ram(result.before.appFootprint)) → \(ram(result.after.appFootprint))")
                    LabeledContent("Mac RAM in use (estimate)",
                                   value: "\(ram(result.before.inUse)) → \(ram(result.after.inUse))")
                    Text("Readings before and after releasing the index. Other activity and allocator reuse can affect both numbers.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func diskCard(_ disk: DiskReading?) -> some View {
        if let disk {
            let v = disk.volume
            let change = monitor.previous?.disks.first { $0.volume.path == v.path }
                .flatMap { disk.availableChange(from: $0) }
            ReadingCard(title: disk.isAPFS ? "Storage · APFS" : "Storage", icon: "internaldrive",
                        badge: v.path, number: bytes(v.available), unit: "available",
                        fraction: Double(v.available) / Double(max(1, v.capacity)),
                        note: change.map { "\(bytes(v.capacity)) total · \(signed($0)) since refresh" }
                            ?? "\(bytes(v.capacity)) total · \(amount(disk.fileSystemFree)) free",
                        left: ("Important use", amount(disk.important)),
                        right: ("Opportunistic", amount(disk.opportunistic)), memory: false)
        } else {
            ContentUnavailableView("Storage unavailable", systemImage: "internaldrive")
                .frame(maxWidth: .infinity, minHeight: 190)
        }
    }

    private func memoryCard(_ m: MemoryReading) -> some View {
        ReadingCard(title: "Memory", icon: "memorychip", badge: "Pressure · " + pressure.rawValue,
                    number: ram(m.inUse), unit: m.inUse == nil ? "" : "in use (est.)",
                    fraction: m.inUse.map { Double($0) / Double(max(1, m.physical)) },
                    note: "\(ram(m.physical)) installed · \(ram(m.available)) available (est.)",
                    left: ("Compressor", ram(m.compressor)), right: ("Swap on disk", ram(m.swapUsed)), memory: true)
    }

    @ViewBuilder private func details(_ m: MemoryReading, disk: DiskReading?) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Panel(name: "Volume capacity", icon: "internaldrive") {
                if let disk {
                    LabeledContent("Filesystem free", value: amount(disk.fileSystemFree))
                    LabeledContent("Available to this user", value: bytes(disk.volume.available))
                    LabeledContent("Extra important-use budget", value: amount(disk.additionalHeadroom))
                    LabeledContent("Purgeable space", value: "Unknown")
                    Text("Important and opportunistic budgets are separate macOS estimates for requested and optional writes. They can include reclaimable caches. The gap cannot measure purgeable files.")
                    Text("APFS volumes can share storage. Snapshots and clones can retain blocks. A change in available space includes all activity and cannot establish bytes recovered by cleanup.")
                } else { Text("No volume readings available.") }
            }
            Panel(name: "Physical memory", icon: "memorychip") {
                LabeledContent("Unused", value: ram(m.unused))
                LabeledContent("File-backed pages", value: ram(m.fileBacked))
                LabeledContent("Purgeable pages", value: ram(m.purgeable))
                LabeledContent("BuildFootprint footprint", value: ram(m.appFootprint))
                Text("Available counts free pages including speculative pages. In use subtracts that estimate from installed RAM. File-backed pages include caches. Reclaimable pages can overlap other counts.")
                Text("The compressor uses RAM. Swap uses disk. macOS manages both. BuildFootprint can only release its own scan.")
                if !model.demo {
                    Text(monitor.eventAt.map { "Last pressure event at " + $0.formatted(date: .omitted, time: .standard) }
                         ?? "Waiting for a macOS pressure event. Check Activity Monitor for the current graph.")
                        .foregroundStyle(.secondary)
                }
            }
        }.font(.callout)
    }
}

private struct ReadingCard: View {
    let title: String
    let icon: String
    let badge: String
    let number: String
    let unit: String
    let fraction: Double?
    let note: String
    let left: (String, String)
    let right: (String, String)
    let memory: Bool

    private var tint: Color { memory ? Color(red: 0.64, green: 0.81, blue: 1) : .mint }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: icon).font(.headline)
                Spacer()
                Text(badge).lineLimit(1).truncationMode(.middle).help(badge).font(.callout)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(number).font(.system(size: 31, weight: .bold, design: .rounded))
                Text(unit).font(.title3)
            }.lineLimit(1).minimumScaleFactor(0.7).accessibilityElement(children: .combine)
            GeometryReader { area in
                Capsule().fill(.white.opacity(0.18))
                if let fraction {
                    Capsule().fill(tint).frame(width: area.size.width * min(1, max(0, fraction)))
                }
            }.frame(height: 6).accessibilityHidden(true)
            Text(note).font(.callout).foregroundStyle(.white.opacity(0.87)).lineLimit(1).minimumScaleFactor(0.78)
            HStack(spacing: 14) {
                stat(left)
                stat(right)
            }
        }
        .padding(18)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Color(red: 0.07, green: 0.15, blue: 0.26),
                                            memory ? Color(red: 0.22, green: 0.25, blue: 0.49)
                                                   : Color(red: 0.03, green: 0.35, blue: 0.37)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 16))
    }

    private func stat(_ item: (String, String)) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.0).font(.callout).foregroundStyle(.white.opacity(0.83))
            Text(item.1).font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .lineLimit(1).minimumScaleFactor(0.8).accessibilityElement(children: .combine)
    }
}
