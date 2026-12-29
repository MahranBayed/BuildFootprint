import FootprintCore
import SwiftUI

struct StorageReviewView: View {
    let review: StorageReview
    @State private var group: StorageReview.Group?

    var body: some View {
        Panel(name: "Review only", icon: "lock.shield") {
            Text("BuildFootprint never removes files. Nested folders and shared APFS blocks can overlap, so allocated size can’t predict how much space you’d get back.")
            Text("Simulators and worktrees appear when their status needs review or their folder was last modified at least \(StorageReview.ageThresholdDays) days ago. Files inside may still be in use.")
                .font(.callout).foregroundStyle(.secondary)
            if review.unmeasuredCount > 0 {
                Label("\(review.unmeasuredCount) unmeasured · Check scan coverage and registrations before drawing conclusions.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary, .orange)
            }
        }
        if review.count == 0 {
            ContentUnavailableView("No matches in this scan", systemImage: "folder.badge.questionmark",
                                   description: Text("Check scan coverage or include a project and its developer folders."))
        } else {
            Picker("Review category", selection: $group) {
                Text("All (\(review.count))").tag(StorageReview.Group?.none)
                ForEach(StorageReview.Group.allCases, id: \.self) { category in
                    Text("\(category.rawValue) (\(review.entries(in: category).count))").tag(Optional(category))
                }
            }
            .labelsHidden().pickerStyle(.segmented)
            let rows = group.map { review.entries(in: $0) } ?? review.entries
            if rows.isEmpty {
                ContentUnavailableView("No matches for this category", systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text("Choose All to see the other entries in this scan."))
            } else {
                Panel(name: "By allocated size", icon: "arrow.down") {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(rows.indices, id: \.self) { index in
                            ReviewRow(entry: rows[index])
                            if index != rows.indices.last { Divider() }
                        }
                    }
                    .id(group)
                }
            }
        }
    }
}

private struct ReviewRow: View {
    @Environment(ExplorerModel.self) private var model
    let entry: StorageReview.Entry
    @State private var preview = false

    private var dateLabel: String {
        guard let date = entry.modifiedAt, let days = entry.ageDays else { return "Directory age unknown" }
        let age = days == 0 ? "under 1 day" : days == 1 ? "1 day" : "\(days.formatted()) days"
        return "Directory modified \(date.formatted(date: .abbreviated, time: .omitted)) · \(age) old at scan"
    }

    private var guidance: String {
        switch entry.kind {
        case .simulator: "Check the runtime and preserve app data, including shared containers."
        case .worktree: "Check for uncommitted files and unpushed commits. Git status wasn’t run."
        default: entry.status + "."
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(entry.kind.rawValue).fontWeight(.semibold)
                    if entry.kind == .worktree || entry.kind == .simulator {
                        Text(entry.status).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Text(verbatim: entry.path)
                    .font(.caption.monospaced()).lineLimit(2).truncationMode(.middle)
                    .textSelection(.enabled).help(entry.path)
                Text(guidance).font(.callout).foregroundStyle(.secondary)
                if entry.usage != nil {
                    Text(dateLabel).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if let usage = entry.usage {
                VStack(alignment: .trailing, spacing: 9) {
                    SizeLabel(usage: usage)
                    if entry.canInspect {
                        HStack(spacing: 12) {
                            Button("Browse folder", systemImage: "folder") { model.explore(entry.path) }
                                .buttonStyle(.borderless).labelStyle(.iconOnly).help("Browse this folder")
                            if entry.kind == .moduleCache {
                                Button("Review cache…") { preview = true }
                                    .controlSize(.small).disabled(model.demo)
                                    .alert("Reveal the Xcode module cache?", isPresented: $preview) {
                                        Button("Cancel", role: .cancel) {}
                                        Button("Reveal in Finder") { model.reveal(entry.path) }
                                    } message: {
                                        Text("\(entry.path)\n\(bytes(usage.allocated)) allocated · \(bytes(usage.logical)) logical\n\(dateLabel)\n\nFinder will select the folder. No files will change. Before considering any changes, check its contents and wait for builds and indexing to finish. Xcode may need to rebuild modules.")
                                    }
                            } else {
                                FinderLink(path: entry.path)
                            }
                        }
                    }
                }
            } else {
                Text("Unmeasured").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
