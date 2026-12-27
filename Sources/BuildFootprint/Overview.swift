import FootprintCore
import SwiftUI

func leaf(_ path: String) -> String { (path as NSString).lastPathComponent }
func bytes(_ value: Int64) -> String {
    if value == 0 { return "0 B" }
    if abs(value) < 1000 { return "\(value) B" }
    return ByteCountFormatter.string(fromByteCount: value, countStyle: .decimal)
}
func signed(_ value: Int64) -> String {
    (value > 0 ? "+" : "") + bytes(value)
}

struct Panel<Content: View>: View {
    var name: String
    var icon: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(name, systemImage: icon)
                .font(.headline)
                .labelStyle(.titleAndIcon)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.primary)
            content
        }
        .padding(17)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary, lineWidth: 1))
    }
}

struct SpaceMeter: View {
    var volume: Volume
    private var ratio: Double {
        guard volume.capacity > 0 else { return 0 }
        return min(1, max(0, 1 - Double(volume.free) / Double(volume.capacity)))
    }
    var body: some View {
        HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 7) {
                Label(volume.path, systemImage: "internaldrive")
                    .font(.system(.callout, design: .monospaced).weight(.medium))
                    .foregroundStyle(.white.opacity(0.84))
                    .lineLimit(1).truncationMode(.middle)
                    .help(volume.path)
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(bytes(volume.free))
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                    Text("free").font(.title2.weight(.medium))
                }
                .lineLimit(1).minimumScaleFactor(0.72)
                Text("\(bytes(volume.capacity - volume.free)) used across a \(bytes(volume.capacity)) volume")
                    .font(.callout).foregroundStyle(.white.opacity(0.84))
            }
            Spacer(minLength: 0)
            ZStack {
                Circle().stroke(.white.opacity(0.14), lineWidth: 12)
                Circle().trim(from: 0, to: ratio)
                    .stroke(AngularGradient(colors: [.cyan, .mint, .cyan], center: .center),
                            style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text(ratio.formatted(.percent.precision(.fractionLength(0))))
                        .font(.system(.title2, design: .rounded, weight: .bold))
                    Text("used").font(.caption)
                }
            }
            .frame(width: 106, height: 106)
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 32).padding(.vertical, 23)
        .foregroundStyle(.white)
        .background {
            ZStack(alignment: .trailing) {
                LinearGradient(colors: [Color(red: 0.07, green: 0.15, blue: 0.26),
                                        Color(red: 0.03, green: 0.35, blue: 0.37)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Canvas { context, size in
                    let center = CGPoint(x: size.width - 85, y: size.height / 2)
                    for radius in stride(from: 76, to: 316, by: 13) {
                        let r = CGFloat(radius)
                        let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                        context.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.065)))
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 17))
        }
    }
}

struct Overview: View {
    @Environment(ExplorerModel.self) var model
    let scan: Scan
    private var report: Report { scan.report }
    var body: some View {
        ForEach(report.volumes, id: \.path) { volume in SpaceMeter(volume: volume) }
        HStack(spacing: 16) {
            metric("Allocated", bytes(report.total.allocated), "square.stack.3d.up", .teal)
            Divider()
            metric("Logical", bytes(report.total.logical), "doc.on.doc", .indigo)
            Divider()
            metric("Since last scan", report.delta.map { signed($0.allocated) } ?? "First scan",
                   "chart.line.uptrend.xyaxis", .orange)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        HStack(alignment: .top, spacing: 16) {
            Panel(name: "What changed", icon: "clock.arrow.circlepath") {
                if report.changes.isEmpty {
                    Text(report.delta == nil ? "Rescan the same folders to compare sizes." : "No tracked folders changed.")
                        .foregroundStyle(.secondary)
                }
                ForEach(report.changes.prefix(3), id: \.path) { change in ChangeRow(change: change) }
                Button("View history") { model.page = .history }.buttonStyle(.link)
            }
            Panel(name: "Development", icon: "hammer") {
                let deviceBytes = report.simulators.reduce(0) { $0 + $1.usage.allocated }
                let poster = report.simulators.reduce(0) { $0 + ($1.categories["Poster snapshots"]?.allocated ?? 0) }
                let trees = report.repositories.reduce(0) { $0 + $1.worktrees.count }
                shortcut(.sims, title: "Simulators", value: bytes(deviceBytes))
                shortcut(.sims, title: "Poster snapshots", value: bytes(poster), icon: "photo.stack")
                shortcut(.git, title: "Git worktrees", value: "\(trees)")
                Button("Explore developer folders") { model.page = .dev }.buttonStyle(.link)
            }
        }
        Panel(name: "Largest folders", icon: "folder") {
            ForEach(report.largest.prefix(4)) { folder in
                FolderLine(folder: folder, denominator: report.total.allocated) { model.explore(folder.path) }
            }
            Button("Browse folders") { model.page = .folders }.buttonStyle(.link)
        }
        CoveragePanel(report: report)
    }

    func metric(_ name: String, _ value: String, _ icon: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(name, systemImage: icon)
                .font(.callout).foregroundStyle(.secondary, color)
            Text(value).font(.system(.title2, design: .rounded, weight: .semibold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func shortcut(_ page: Page, title: String, value: String, icon: String? = nil) -> some View {
        Button { model.page = page } label: {
            HStack {
                Label(title, systemImage: icon ?? page.icon)
                    .lineLimit(1).foregroundStyle(.primary, .teal)
                Spacer()
                Text(value).fontWeight(.medium).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct ChangeRow: View {
    @Environment(ExplorerModel.self) var model
    let change: Change
    var body: some View {
        Button { model.explore(change.path) } label: {
            HStack {
                Text(leaf(change.path)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(signed(change.delta.allocated)).fontWeight(.medium).monospacedDigit()
                    .foregroundStyle(change.delta.allocated > 0 ? Color.orange : Color.teal)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("\(change.path) · \(signed(change.delta.logical)) logical")
    }
}

struct CoveragePanel: View {
    let report: Report
    var body: some View {
        let c = report.coverage
        Panel(name: "Scan coverage", icon: "scope") {
            Text("\(c.files.formatted()) files · \(c.folders.formatted()) folders · \(c.unreadable.formatted()) unreadable")
            ForEach(report.roots, id: \.self) { Text($0).font(.callout.monospaced()).textSelection(.enabled) }
            Text("Skipped \(c.skippedLinks) symbolic links, \(c.skippedCloud) cloud placeholders and \(c.skippedMounts) mount boundaries. Counted \(c.duplicateLinks) extra hard links only once.")
                .foregroundStyle(.secondary)
            if !c.examples.isEmpty {
                DisclosureGroup("Unreadable examples") {
                    ForEach(c.examples.indices, id: \.self) { Text(c.examples[$0]).textSelection(.enabled) }
                }
            }
            Text("Logical size counts file lengths. Allocated size counts disk blocks. APFS clones can share blocks, so totals cannot predict reclaimable space. Parent folders include their descendants.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
