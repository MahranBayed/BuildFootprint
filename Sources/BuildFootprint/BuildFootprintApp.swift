import AppKit
import SwiftUI
import FootprintCore
import UniformTypeIdentifiers

@main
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
    case overview = "Overview", review = "Cleanup review", folders = "Folders", git = "Git worktrees"
    case sims = "Simulators", dev = "Developer folders", history = "History"
    var id: Self { self }
    var icon: String {
        switch self {
        case .overview: "chart.pie"
        case .review: "checklist"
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
    var inspectPurgeable = false
    var records: [Baseline] = []
    var review: StorageReview?
    let monitor = SystemMonitor()
    var progressTitle = ""
    var notice: String?
    var release: ReleaseComparison?
    var releasing = false
    var canRelease: Bool { scan != nil && !demo && work == nil && !releasing }
    @ObservationIgnored private(set) var historyLoad: Task<[Baseline], Error>?
    @ObservationIgnored private var historyToken = 0
    var cancelling = false
    var work: Task<PreparedScan, Error>?

    init() {
        do {
            let sample = try Demo.makeScan()
            scan = sample
            review = try StorageReview(scan: sample)
        }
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
        guard work == nil, !releasing else { return }
        cancelHistoryLoad()
        let selection = scope
        let prior = demo ? nil : scan
        let save = historyEnabled
        let inspect = inspectPurgeable
        progressTitle = "Opening folders…"
        notice = nil
        cancelling = false
        let (steps, progress) = AsyncStream<ScanStep>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task.detached(priority: .utility) {
            defer { progress.finish() }
            return try PreparedScan.run(roots: selection.roots, prior: prior, save: save, inspectPurgeable: inspect) {
                progress.yield($0)
            }
        }
        work = task
        Task {
            defer { work = nil; cancelling = false }
            var next = ContinuousClock.now
            for await step in steps {
                if case .scan(.reading) = step {
                    guard ContinuousClock.now >= next else { continue }
                    next = .now + .milliseconds(180)
                }
                progressTitle = step.title
            }
            do {
                let result = try await task.value
                guard !cancelling else { throw CancellationError() }
                demo = false
                release = nil
                folderStack = []
                scannedScope = selection
                scan = result.scan
                review = result.review
                if save { records = result.records }
                errorMessage = result.historyError
                page = .overview
                refreshSystem()
            } catch is CancellationError {
                notice = "Scan cancelled. The previous view is unchanged."
            } catch {
                errorMessage = "Could not complete the scan. Check folder access and try again. " + error.localizedDescription
            }
        }
    }

    func cancel() {
        guard let work else { return }
        cancelling = true
        work.cancel()
    }

    func refreshSystem() {
        guard !releasing else { return }
        if demo {
            demo = false
            scan = nil
            review = nil
            page = .overview
            folderStack = []
            notice = nil
        }
        let paths = scan?.report.volumes.map(\.path) ?? []
        monitor.refresh(paths: paths.isEmpty ? ["/System/Volumes/Data"] : paths)
    }

    // Drop only our references to the index and in-memory comparison. Avoid
    // touching files, other processes, swap or the system's filesystem caches.
    func releaseScan() {
        guard canRelease else { return }
        releasing = true
        cancelHistoryLoad()
        let before = MemoryReading.read()
        scan = nil
        review = nil
        folderStack = []
        scannedScope = nil
        records = []
        notice = nil
        page = .overview
        Task {
            // Give SwiftUI a chance to release views that held the previous scan.
            try? await Task.sleep(for: .milliseconds(600))
            release = ReleaseComparison(before: before, after: .read())
            releasing = false
            refreshSystem()
        }
    }

    private func cancelHistoryLoad() {
        historyToken += 1
        historyLoad?.cancel()
        historyLoad = nil
    }

    func setHistory(_ enabled: Bool) {
        guard work == nil else { return }
        historyEnabled = enabled
        cancelHistoryLoad()
        let token = historyToken
        records = []
        // A sample can opt in for the next scan but must never display saved paths.
        guard enabled, !demo, scan != nil else { return }
        let load = Task.detached(priority: .utility) { try History().load() }
        historyLoad = load
        Task {
            let result = await load.result
            guard historyToken == token else { return }
            historyLoad = nil
            do { records = try result.get() }
            catch { errorMessage = error.localizedDescription }
        }
    }

    func export() {
        guard let report = scan?.report else { return }
        let panel = NSSavePanel()
        panel.title = "Export redacted summary"
        panel.message = "Only aggregate counts and sizes are included. Names, identifiers and paths are excluded."
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = demo ? "sample-summary.json" : "storage-summary.json"
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                do {
                    try await Task.detached(priority: .utility) {
                        try report.json(redacted: true).write(to: url, options: .atomic)
                    }.value
                } catch { errorMessage = error.localizedDescription }
            }
        }
    }

    func reveal(_ path: String) {
        guard !demo, scan?.canReveal(path) == true else {
            errorMessage = "This folder changed or is no longer accessible. Rescan before revealing it."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path, isDirectory: true)])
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
                    ForEach([Page.overview, .review, .folders, .history]) { page in
                        Label(page.rawValue, systemImage: page.icon).tag(page)
                            .disabled(model.scan == nil && page != .overview)
                    }
                }
                Section("Development") {
                    ForEach([Page.git, .sims, .dev]) { page in
                        Label(page.rawValue, systemImage: page.icon).tag(page)
                            .disabled(model.scan == nil && page != .overview)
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
                        Text(model.cancelling ? "Stopping scan…" : "\(model.scope.title) · \(model.progressTitle)")
                            .monospacedDigit()
                        Spacer()
                        Button("Cancel") {
                            model.cancel()
                        }.disabled(model.cancelling)
                    }
                    .padding(12).background(.bar)
                }
                if let notice = model.notice {
                    Text(notice).font(.callout).padding(8)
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
                                    Text(model.work == nil ? model.scannedScope?.title ?? "" : "Previous scan")
                                        .lineLimit(1).truncationMode(.middle)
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
                            case .review:
                                if let review = model.review { StorageReviewView(review: review) }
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
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            Text("System overview").font(.largeTitle.bold())
                            SystemDashboard()
                            ContentUnavailableView("No folder scan loaded", systemImage: "folder",
                                description: Text("Choose a scope in the toolbar and click Scan to see growth, build caches and worktrees."))
                        }
                        .padding(26)
                    }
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
                    Divider()
                    Toggle("Check purgeable files (slower)", isOn: $model.inspectPurgeable)
                } label: {
                    Label(model.scope.title, systemImage: "internaldrive").labelStyle(.titleAndIcon)
                }
                .disabled(model.work != nil || model.releasing)
                .help("Choose what the next scan will measure")
                Button {
                    model.run()
                } label: {
                    Label(model.scope == model.scannedScope ? "Rescan" : "Scan", systemImage: "arrow.clockwise")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("r")
                .disabled(model.work != nil || model.releasing)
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
