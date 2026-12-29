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

struct Overview: View {
    @Environment(ExplorerModel.self) var model
    let scan: Scan
    private var report: Report { scan.report }
    var body: some View {
        SystemDashboard()
        HStack {
            Label("Scanned folders", systemImage: "folder").font(.headline)
            Spacer()
            Toggle("Check purgeable files", isOn: Bindable(model).inspectPurgeable)
                .help("Also read macOS file flags on the next scan. This adds a metadata request per measured file.")
                .disabled(model.work != nil)
            if let review = model.review {
                Button("Cleanup review (\(review.count))", systemImage: "checklist") { model.page = .review }
            }
        }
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
        if let flags = scan.purgeable {
            Panel(name: "Purgeable files in this scan", icon: "doc.text.magnifyingglass") {
                if flags.inspected > 0 {
                    LabeledContent("Marked by macOS · \(flags.marked.formatted()) files",
                                   value: "\(bytes(flags.allocated)) allocated")
                    LabeledContent("Of those, possibly shared", value: bytes(flags.possiblyShared))
                } else {
                    Text("No file flags available.")
                }
                Text("\(flags.inspected.formatted()) checked · \(flags.unknown.formatted()) unknown. macOS decides what to reclaim. Shared blocks and snapshots can retain space.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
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
