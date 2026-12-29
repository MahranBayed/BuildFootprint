import Foundation
import FootprintCore

enum ScanStep: Sendable {
    case scan(FootprintCore.Scanner.Progress)
    case comparing, history

    var title: String {
        switch self {
        case let .scan(.reading(folders, files)): "\(folders.formatted()) folders · \(files.formatted()) files"
        case .scan(.ranking): "Ranking folders…"
        case .scan(.repositories): "Checking worktrees…"
        case .scan(.simulators): "Checking simulators…"
        case .comparing: "Preparing comparison…"
        case .history: "Saving local history…"
        }
    }
}

struct PreparedScan: Sendable {
    var scan: Scan
    let review: StorageReview
    var records: [Baseline] = []
    var historyError: String?

    static func run(roots: [String], prior: Scan?, save: Bool, inspectPurgeable: Bool,
                    report: @escaping @Sendable (ScanStep) -> Void) throws -> Self {
        try Task.checkCancellation()
        let result = try FootprintCore.Scanner.scanWithProgress(roots: roots, inspectPurgeable: inspectPurgeable) {
            report(.scan($0))
        }
        guard !result.report.roots.isEmpty else { throw CocoaError(.fileReadNoPermission) }
        report(.comparing)
        let review = try StorageReview(scan: result)
        let previous = prior?.report.roots == result.report.roots ? prior?.baseline : nil
        try Task.checkCancellation()
        var output = PreparedScan(scan: result.comparing(with: previous), review: review)
        try Task.checkCancellation()
        if save {
            report(.history)
            do {
                let history = History()
                let saved = try history.record(result)
                if saved.report.previousDate != nil { output.scan = saved }
                output.records = try history.load()
            } catch is CancellationError { throw CancellationError() }
            catch { output.historyError = "The scan finished, but local history failed. \(error.localizedDescription)" }
        }
        try Task.checkCancellation()
        return output
    }
}
