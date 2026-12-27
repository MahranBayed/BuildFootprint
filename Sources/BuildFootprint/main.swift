import AppKit
import SwiftUI
import FootprintCore
import UniformTypeIdentifiers

struct BuildFootprintApp: App {
    var body: some Scene {
        Window("BuildFootprint", id: "main") {
            Explorer()
                .frame(minWidth: 940, minHeight: 610)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 1120, height: 750)
        .commands { SidebarCommands() }
    }
}

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", folders = "Folders", git = "Git worktrees"
    case sims = "Simulators", dev = "Developer folders", history = "History"
    var id: Self { self }
    var icon: String {
        switch self {
        case .overview: "chart.pie"
        case .folders: "folder"
        case .git: "arrow.triangle.branch"
        case .sims: "iphone.gen3"
        case .dev: "hammer"
        case .history: "clock.arrow.circlepath"
        }
    }
}

enum Scope: Equatable {
    case home, local, folders([String])
    var title: String {
        switch self {
        case .home: "Home & developer tools"
        case .local: "All local volumes"
        case let .folders(paths): paths.count == 1 ? leaf(paths[0]) : "\(paths.count) folders"
        }
    }
    var roots: [String] {
        switch self {
        case .home: FootprintCore.Scanner.defaultRoots
        case .local: FootprintCore.Scanner.localRoots
        case let .folders(paths): paths
        }
    }
}

@MainActor @Observable final class ExplorerModel {
    var page: Page? = .overview
    var scope: Scope = .home
    var scan: Scan?
    var demo = true
    var errorMessage: String?
    var folderStack: [String] = []
    var scannedScope: Scope?
    var historyEnabled = false
    var records: [Baseline] = []
    var count = 0
    var cancelling = false
    var work: Task<Scan, Error>?

    init() {
        do { scan = try Demo.makeScan() }
        catch { errorMessage = error.localizedDescription }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose folders to measure"
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK, !panel.urls.isEmpty { scope = .folders(panel.urls.map(\.path)) }
    }

    func run() {
        guard work == nil else { return }
        let selection = scope
        let prior = demo ? nil : scan?.baseline
        count = 0
        cancelling = false
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            try FootprintCore.Scanner.scan(roots: selection.roots) { [weak self] n in
                Task { @MainActor [weak self] in self?.count = n }
            }
        }
        work = task
        Task {
            defer { work = nil; cancelling = false }
            do {
                let result = try await task.value
                if cancelling { return }
                var compared = result.comparing(with: prior)
                if historyEnabled && !result.report.roots.isEmpty {
                    do {
                        let saved = try await Task.detached {
                            let history = History()
                            let updated = try history.record(result)
                            return (updated, try history.load())
                        }.value
                        if saved.0.report.previousDate != nil { compared = saved.0 }
                        records = saved.1
                    } catch {
                        errorMessage = "The scan finished, but local history failed. \(error.localizedDescription)"
                    }
                }
                demo = false
                folderStack = []
                scannedScope = selection
                scan = compared
                page = .overview
            } catch is CancellationError {
                // Keep the last complete report visible.
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func setHistory(_ enabled: Bool) {
        historyEnabled = enabled
        if !enabled { records = []; return }
        do { records = try History().load() }
        catch { errorMessage = error.localizedDescription }
    }

    func export() {
        guard let report = scan?.report else { return }
        let panel = NSSavePanel()
        panel.title = "Export redacted summary"
        panel.message = "Only aggregate counts and sizes are included. Names, identifiers and paths are excluded."
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = demo ? "sample-summary.json" : "storage-summary.json"
        if panel.runModal() == .OK, let url = panel.url {
            do { try report.json(redacted: true).write(to: url, options: .atomic) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    func explore(_ path: String) {
        guard scan?.folder(path) != nil else { return }
        folderStack = [path]
        page = .folders
    }
}

struct Explorer: View {
    @State private var model = ExplorerModel()

    var body: some View {
        NavigationSplitView {
            List(selection: $model.page) {
                Section("Storage") {
                    ForEach([Page.overview, .folders, .history]) { page in
                        Label(page.rawValue, systemImage: page.icon).tag(page)
                    }
                }
                Section("Development") {
                    ForEach([Page.git, .sims, .dev]) { page in
                        Label(page.rawValue, systemImage: page.icon).tag(page)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 175, ideal: 205, max: 265)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 9) {
                    Divider()
                    Label("Read-only scanner", systemImage: "lock.shield")
                        .font(.callout.weight(.medium))
                    Text("Runs locally on this Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 15).padding(.bottom, 18)
            }
        } detail: {
            VStack(spacing: 0) {
                if model.work != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(model.cancelling ? "Stopping scan…" : "\(model.count.formatted()) folders visited")
                            .monospacedDigit()
                        Spacer()
                        Button("Cancel") {
                            model.cancelling = true
                            model.work?.cancel()
                        }.disabled(model.cancelling)
                    }
                    .padding(12).background(.bar)
                }
                if let scan = model.scan {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            HStack {
                                Text((model.page ?? .overview).rawValue).font(.largeTitle.bold())
                                Spacer()
                                if model.demo {
                                    Label("Sample data", systemImage: "sparkle.magnifyingglass")
                                        .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                                        .help("Fictional examples. Choose a scope and click Scan to inspect your Mac.")
                                } else {
                                    Text(scan.report.scannedAt.formatted(date: .abbreviated, time: .shortened))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if scan.report.coverage.unreadable > 0 || scan.report.roots.isEmpty {
                                Label("Incomplete scan · \(scan.report.coverage.unreadable) unreadable locations. Check coverage in Overview.",
                                      systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                            }
                            switch model.page ?? .overview {
                            case .overview: Overview(scan: scan)
                            case .folders: Folders(scan: scan)
                            case .git: Repositories(report: scan.report)
                            case .sims: Devices(report: scan.report)
                            case .dev: DeveloperFolders(report: scan.report)
                            case .history: Timeline(report: scan.report)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 26).padding(.vertical, 20)
                    }
                    .id("\(model.page?.rawValue ?? "")-\(scan.report.scannedAt.timeIntervalSince1970)-\(model.folderStack.last ?? "")")
                } else {
                    ContentUnavailableView("Choose a scan", systemImage: "internaldrive")
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .environment(model)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Button("Home & developer tools") { model.scope = .home }
                    Button("All local volumes") { model.scope = .local }
                    Button("Choose folders…") { model.chooseFolder() }
                } label: {
                    Label(model.scope.title, systemImage: "internaldrive").labelStyle(.titleAndIcon)
                }
                .disabled(model.work != nil)
                .help("Choose what the next scan will measure")
                Button {
                    model.run()
                } label: {
                    Label(model.scope == model.scannedScope ? "Rescan" : "Scan", systemImage: "arrow.clockwise")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("r")
                .disabled(model.work != nil)
                Button("Export redacted summary", systemImage: "square.and.arrow.up") { model.export() }
                    .help("Export redacted JSON")
                    .disabled(model.scan == nil)
            }
        }
        .alert("BuildFootprint", isPresented: Binding(get: { model.errorMessage != nil },
                                                       set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}

BuildFootprintApp.main()
