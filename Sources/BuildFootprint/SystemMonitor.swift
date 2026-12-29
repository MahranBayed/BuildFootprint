import AppKit
import FootprintCore

enum Pressure: String {
    case waiting = "Awaiting event", normal = "Normal", warning = "Warning", critical = "Critical"
    static func interpret(_ event: DispatchSource.MemoryPressureEvent) -> Self {
        if event.contains(.critical) { return .critical }
        if event.contains(.warning) { return .warning }
        if event.contains(.normal) { return .normal }
        return .waiting
    }
}

struct SystemSnapshot: Sendable {
    let memory: MemoryReading
    let disks: [DiskReading]
    let unavailable: Int
    let sampledAt: Date

    static var example: Self {
        Self(memory: .example, disks: [.example], unavailable: 0, sampledAt: Date())
    }

    static func read(paths: [String]) -> Self {
        let results = paths.compactMap { path in
            Task.isCancelled ? nil : DiskReading.read(path: path)
        }
        return Self(memory: .read(), disks: results, unavailable: paths.count - results.count, sampledAt: Date())
    }
}

/// Monitoring starts only after an explicit request. A refresh samples counters
/// and volume budgets once. It does not walk the filesystem or poll a timer.
@MainActor @Observable final class SystemMonitor {
    private(set) var current: SystemSnapshot?
    private(set) var previous: SystemSnapshot?
    private(set) var pressure = Pressure.waiting
    private(set) var eventAt: Date?
    private(set) var refreshing = false
    @ObservationIgnored private var source: (any DispatchSourceMemoryPressure)?
    @ObservationIgnored private var reading: Task<SystemSnapshot, Never>?
    @ObservationIgnored private var generation = 0

    func refresh(paths: [String]) {
        if source == nil {
            let events = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
            events.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let flags = self.source?.data else { return }
                    self.pressure = Pressure.interpret(flags)
                    self.eventAt = Date()
                }
            }
            source = events
            events.activate()
        }
        reading?.cancel()
        generation += 1
        let token = generation
        refreshing = true
        let task = Task.detached(priority: .utility) { SystemSnapshot.read(paths: paths) }
        reading = task
        Task {
            let result = await task.value
            guard token == generation else { return }
            previous = current
            current = result
            reading = nil
            refreshing = false
        }
    }
}

struct ReleaseComparison {
    let before: MemoryReading
    let after: MemoryReading
}
