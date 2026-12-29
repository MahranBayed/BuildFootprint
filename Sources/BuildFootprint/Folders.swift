import SwiftUI
import FootprintCore

struct FinderLink: View {
    @Environment(ExplorerModel.self) var model
    let path: String
    var body: some View {
        Button("Reveal in Finder", systemImage: "magnifyingglass") {
            model.reveal(path)
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
        .help(model.demo ? "Finder is unavailable for sample data" : "Reveal in Finder")
        .disabled(model.demo || model.scan?.folder(path) == nil)
    }
}

struct SizeLabel: View {
    let usage: Usage
    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(bytes(usage.allocated)).fontWeight(.medium)
            Text("\(bytes(usage.logical)) logical").font(.caption).foregroundStyle(.secondary)
        }.monospacedDigit().fixedSize()
    }
}

struct FolderLine: View {
    let folder: Folder
    let denominator: Int64
    var showCaution = false
    let action: () -> Void
    var body: some View {
        HStack(spacing: 14) {
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: "folder.fill").font(.title2).foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(folder.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text(folder.path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        if showCaution {
                            Text(folder.caution).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 6)
                    ProgressView(value: min(1, Double(folder.usage.allocated) / Double(max(1, denominator))))
                        .progressViewStyle(.linear).tint(.teal).frame(width: 72)
                        .accessibilityHidden(true)
                    SizeLabel(usage: folder.usage).frame(width: 105, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(folder.path)
            FinderLink(path: folder.path)
        }
    }
}

struct Folders: View {
    @Environment(ExplorerModel.self) var model
    var scan: Scan
    var body: some View {
        if let path = model.folderStack.last, let parent = scan.folder(path) {
            HStack {
                Button("Back", systemImage: "chevron.left") { _ = model.folderStack.popLast() }
                let above = (path as NSString).deletingLastPathComponent
                if path != above && scan.folder(above) != nil {
                    Button("Parent folder", systemImage: "arrow.up") { model.folderStack.append(above) }
                }
                Button("All folders") { model.folderStack = [] }
            }
            Panel(name: parent.name, icon: "folder.fill") {
                HStack {
                    Text(parent.path).font(.callout.monospaced()).textSelection(.enabled)
                    Spacer()
                    SizeLabel(usage: parent.usage)
                    FinderLink(path: path)
                }
                Text(parent.caution).foregroundStyle(.secondary)
            }
            ChildFolders(scan: scan, parent: parent)
        } else {
            Panel(name: "Scanned locations", icon: "internaldrive") {
                ForEach(scan.report.roots, id: \.self) { path in
                    if let folder = scan.folder(path) {
                        FolderLine(folder: folder, denominator: scan.report.total.allocated) {
                            model.explore(path)
                        }
                    }
                }
            }
            Panel(name: "Largest folders", icon: "chart.bar") {
                Text("Sorted by allocated size. Each row includes its subfolders.").foregroundStyle(.secondary)
                LazyVStack(spacing: 15) {
                    ForEach(scan.report.largest) { folder in
                        FolderLine(folder: folder, denominator: scan.report.total.allocated) {
                            model.explore(folder.path)
                        }
                    }
                }
            }
        }
    }
}

private struct ChildFolders: View {
    @Environment(ExplorerModel.self) var model
    let scan: Scan
    let parent: Folder
    @State private var contents: (rows: [Folder], direct: Usage)?

    var body: some View {
        Panel(name: "Inside this folder", icon: "list.bullet") {
            if let contents {
                HStack {
                    Text("Files directly inside").foregroundStyle(.secondary)
                    Spacer()
                    SizeLabel(usage: contents.direct)
                }
                Divider()
                LazyVStack(spacing: 15) {
                    ForEach(contents.rows) { child in
                        FolderLine(folder: child, denominator: parent.usage.allocated) {
                            model.folderStack.append(child.path)
                        }
                    }
                }
            } else {
                ProgressView("Sorting folders…")
            }
        }
        .task(id: parent.path) {
            let task = Task.detached(priority: .userInitiated) { [scan, parent] in
                try scan.loadChildren(of: parent.path)
            }
            let result = await withTaskCancellationHandler {
                try? await task.value
            } onCancel: { task.cancel() }
            if !Task.isCancelled { contents = result }
        }
    }
}

struct DeveloperFolders: View {
    @Environment(ExplorerModel.self) var model
    let report: Report
    @State private var kind = "All"
    var body: some View {
        if report.developerFolders.isEmpty {
            ContentUnavailableView("No developer folders found", systemImage: "hammer")
        } else {
            Picker("Category", selection: $kind) {
                Text("All").tag("All")
                ForEach(Set(report.developerFolders.map(\.kind)).sorted(), id: \.self) { Text($0) }
            }.frame(maxWidth: 300)
            Panel(name: "Builds, dependencies and tools", icon: "hammer") {
                Text("Matches use common folder names. Verify their contents in Finder.").foregroundStyle(.secondary)
                LazyVStack(spacing: 16) {
                    ForEach(report.developerFolders.filter { kind == "All" || $0.kind == kind }) { folder in
                        FolderLine(folder: folder, denominator: report.total.allocated, showCaution: true) {
                            model.explore(folder.path)
                        }
                    }
                }
            }
        }
    }
}

struct Timeline: View {
    @Environment(ExplorerModel.self) var model
    let report: Report
    var body: some View {
        Panel(name: "Local history", icon: "clock") {
            Toggle("Keep scan history on this Mac", isOn: Binding(get: { model.historyEnabled }, set: { model.setHistory($0) }))
                .toggleStyle(.switch).disabled(model.work != nil)
            Text("When enabled, the next scans save folder paths and sizes in Application Support. Switching this off leaves previous records on disk. Sample data stays in memory.")
                .foregroundStyle(.secondary)
            ForEach(model.records.indices, id: \.self) { index in
                let record = model.records[index]
                HStack {
                    VStack(alignment: .leading) {
                        Text(record.date.formatted(date: .abbreviated, time: .standard))
                        Text(record.roots.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    SizeLabel(usage: record.total)
                }
            }
        }
        Panel(name: model.demo ? "Sample comparison" : "Folder changes", icon: "chart.line.uptrend.xyaxis") {
            if let date = report.previousDate, let delta = report.delta {
                Text("\(signed(delta.allocated)) allocated since \(date.formatted())").font(.title3.weight(.medium))
                Text("Only tracked paths found in both scans are compared. Nested changes can overlap.")
                    .foregroundStyle(.secondary)
                LazyVStack {
                    ForEach(report.changes, id: \.path) { change in
                        VStack(alignment: .leading, spacing: 1) {
                            ChangeRow(change: change)
                            Text(change.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            } else {
                Text("Rescan the same locations to compare sizes.").foregroundStyle(.secondary)
            }
        }
    }
}
