import AppKit
import Observation

/// The log of app use without a timer: records it, keeps it in its own file, and turns blocks into sessions.
/// The file is separate from the task database and is never part of a backup.
@MainActor @Observable
final class UntrackedTime {
    static let fileName = "Disciplina-usage.json"

    /// What the views show. It follows the live log about once a minute, so sampling does not redraw them.
    private(set) var log: UsageLog
    /// Counts requests to show today's untracked time in the main window.
    private(set) var showRequests = 0

    @ObservationIgnored private var recorder: UsageRecorder
    @ObservationIgnored private let file: URL?
    /// Seconds per settings "minute"; 1 in seconds mode.
    @ObservationIgnored private let unit: TimeInterval
    @ObservationIgnored private var publishedAt: Date?
    @ObservationIgnored private var names: [String: String] = [:]

    init(file: URL?, unit: TimeInterval) {
        self.file = file
        self.unit = unit
        let stored = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(UsageLog.self, from: $0) }
        let log = stored ?? UsageLog()
        self.log = log
        recorder = UsageRecorder(log: log, ignored: Set([Bundle.main.bundleIdentifier].compactMap { $0 }))
    }

    // MARK: Recording

    func observe(_ sample: PresenceSample, settings: PresenceSettings) {
        recorder.observe(sample, settings: settings, unit: unit)
        if let publishedAt, abs(sample.date.timeIntervalSince(publishedAt)) < unit { return }
        publishedAt = sample.date
        recorder.log.prune(before: sample.date.addingTimeInterval(-Double(settings.retentionDays) * 86_400))
        flush()
    }

    func wake() { recorder.wake() }

    /// Shows and saves what was recorded so far.
    func flush() {
        guard recorder.log != log else { return }
        log = recorder.log
        #if DEBUG
        if unit == 1 { print("[usage] \(log.spans.map { "\($0.bundleID) \(Int($0.seconds))s" })"); fflush(stdout) }
        #endif
        guard let file, let data = try? JSONEncoder().encode(log) else { return }
        try? data.write(to: file, options: .atomic)
    }

    // MARK: Reviewing

    func blocks(on day: LocalDay, store: TaskStore, settings: PresenceSettings) -> [UntrackedBlock] {
        let calendar = LocalDay.calendar()
        guard !log.spans.isEmpty, let date = try? day.date(calendar: calendar),
              let period = calendar.dateInterval(of: .day, for: date) else { return [] }
        // Time a session already covers is not untracked. Deleting an assigned session brings its block back.
        let recorded = store.sessions.compactMap { session -> DateInterval? in
            guard let end = session.endedAt, end > session.startedAt, end > period.start, session.startedAt < period.end else { return nil }
            return DateInterval(start: session.startedAt, end: end)
        }
        return log.blocks(in: period, recorded: recorded, excluding: Set(settings.excludedBundleIDs),
                          minimum: 5 * unit, gap: 5 * unit)
    }

    func dismiss(_ block: UntrackedBlock) {
        recorder.log.remove(from: block.start, to: block.end)
        flush()
    }

    func deleteLog() {
        recorder.clear()
        flush()
    }

    func requestShow() { showRequests += 1 }

    func name(for bundleID: String) -> String {
        if let name = names[bundleID] { return name }
        let name = PresenceSettingsSection.name(for: bundleID)
        names[bundleID] = name
        return name
    }
}
