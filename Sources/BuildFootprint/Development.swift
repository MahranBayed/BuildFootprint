import FootprintCore
import SwiftUI

struct StorageRow: View {
    @Environment(ExplorerModel.self) var model
    let title: String
    let subtitle: String
    let path: String
    let usage: Usage
    var verified = true
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium).textSelection(.enabled)
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                Text(path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            if verified, model.scan?.folder(path) != nil {
                SizeLabel(usage: usage)
                Button("Browse folder", systemImage: "folder") { model.explore(path) }
                    .buttonStyle(.borderless).labelStyle(.iconOnly).help("Browse this folder")
                FinderLink(path: path)
            } else {
                Text("Unmeasured").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct Repositories: View {
    let report: Report
    @State private var query = ""
    var body: some View {
        if report.repositories.isEmpty {
            ContentUnavailableView("No Git repositories found", systemImage: "arrow.triangle.branch")
        } else {
            TextField("Filter by path or branch", text: $query).textFieldStyle(.roundedBorder)
            Text("Checkout sizes exclude shared Git data and nested repositories. Worktrees can contain uncommitted changes.")
                .foregroundStyle(.secondary)
            LazyVStack(spacing: 14) {
                ForEach(report.repositories.filter(matches), id: \.commonDirectory) { repo in
                    Panel(name: leaf(repo.path), icon: "arrow.triangle.branch") {
                        Text(repo.path).font(.callout.monospaced()).textSelection(.enabled)
                        StorageRow(title: "Shared Git data", subtitle: "Counted once per repository",
                                   path: repo.commonDirectory, usage: repo.shared)
                        ForEach(repo.worktrees.indices, id: \.self) { index in
                            let tree = repo.worktrees[index]
                            Divider()
                            StorageRow(title: tree.branch ?? "No branch name", subtitle: tree.status,
                                       path: tree.path, usage: tree.usage, verified: tree.ownsCheckoutBytes)
                        }
                    }
                }
            }
        }
    }
    private func matches(_ repo: Repository) -> Bool {
        query.isEmpty || repo.path.localizedCaseInsensitiveContains(query) || repo.worktrees.contains {
            $0.path.localizedCaseInsensitiveContains(query) || ($0.branch ?? "").localizedCaseInsensitiveContains(query)
        }
    }
}

struct Devices: View {
    let report: Report
    @State private var path: String?
    @State private var query = ""
    var body: some View {
        if let device = report.simulators.first(where: { $0.path == path }) ?? report.simulators.first {
            Picker("Device", selection: Binding(get: { device.path }, set: { path = $0; query = "" })) {
                ForEach(report.simulators, id: \.path) { sim in
                    Text("\(sim.name) · \(sim.udid.prefix(8)) · \(bytes(sim.usage.allocated))").tag(sim.path)
                }
            }
            Panel(name: device.name, icon: "iphone.gen3") {
                StorageRow(title: device.runtime ?? "Unknown runtime", subtitle: device.status,
                           path: device.path, usage: device.usage)
                Text("Inspect app state before changing simulators. Unmatched folders may still contain personal data.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Panel(name: "On this device", icon: "chart.bar") {
                let categories = device.categories.keys.sorted {
                    let a = device.categories[$0] ?? .zero
                    let b = device.categories[$1] ?? .zero
                    return a.allocated == b.allocated ? $0 < $1 : a.allocated > b.allocated
                }
                if categories.isEmpty { Text("No data folder observed.").foregroundStyle(.secondary) }
                ForEach(categories, id: \.self) { category in
                    let usage = device.categories[category] ?? .zero
                    HStack(spacing: 15) {
                        Text(category).frame(width: 156, alignment: .leading)
                        ProgressView(value: Double(usage.allocated) / Double(max(1, device.usage.allocated)))
                            .progressViewStyle(.linear)
                            .tint(category == "Poster snapshots" ? .indigo : .teal)
                        SizeLabel(usage: usage).frame(width: 125, alignment: .trailing)
                    }
                }
            }
            Panel(name: "Apps and containers", icon: "square.grid.2x2") {
                if device.apps.isEmpty {
                    Text("No containers observed.").foregroundStyle(.secondary)
                } else {
                    TextField("Filter by identifier or type", text: $query).textFieldStyle(.roundedBorder)
                    LazyVStack(spacing: 16) {
                        ForEach(device.apps.filter {
                            query.isEmpty || $0.identifier.localizedCaseInsensitiveContains(query)
                            || $0.kind.localizedCaseInsensitiveContains(query)
                        }, id: \.path) { app in
                            StorageRow(title: app.identifier, subtitle: app.kind, path: app.path, usage: app.usage)
                        }
                    }
                }
            }
        } else {
            ContentUnavailableView("No simulator folders found", systemImage: "iphone.gen3")
        }
    }
}
