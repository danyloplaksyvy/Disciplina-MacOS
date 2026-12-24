import Foundation

/// One app in front while no timer was running.
struct UsageSpan: Equatable, Codable, Sendable {
    let bundleID: String
    var start: Date
    var end: Date
    var seconds: TimeInterval { end.timeIntervalSince(start) }
}

/// A stretch of untracked time to assign to a task or dismiss.
struct UntrackedBlock: Identifiable, Equatable, Sendable {
    struct App: Equatable, Sendable {
        let bundleID: String
        var seconds: TimeInterval
    }
    let start: Date
    var end: Date
    /// Longest used first.
    var apps: [App]
    var id: Date { start }
    /// Time in use. Short gaps inside the block are not counted, so this can be less than `end - start`.
    var seconds: TimeInterval { apps.reduce(0) { $0 + $1.seconds } }
    var milliseconds: Int64 { Int64((seconds * 1000).rounded()) }
}

/// App use without a timer, oldest first. Only bundle identifiers and times are kept.
struct UsageLog: Equatable, Codable, Sendable {
    private(set) var spans: [UsageSpan] = []

    mutating func record(_ bundleID: String, from start: Date, to end: Date) {
        guard end > start else { return }
        // The clock was set back: what was logged "later" than now cannot be right.
        if let last = spans.last, last.end.timeIntervalSince(start) > 1 { remove(from: start, to: .distantFuture) }
        if let last = spans.last, last.bundleID == bundleID, abs(start.timeIntervalSince(last.end)) <= 1 {
            spans[spans.count - 1].end = end
        } else {
            spans.append(UsageSpan(bundleID: bundleID, start: max(start, spans.last?.end ?? start), end: end))
        }
    }

    mutating func remove(from start: Date, to end: Date) {
        guard end > start else { return }
        spans = Self.cut(spans, start, end)
    }

    mutating func prune(before date: Date) {
        if let first = spans.first, first.end < date { spans.removeAll { $0.end < date } }
    }

    private static func cut(_ spans: [UsageSpan], _ start: Date, _ end: Date) -> [UsageSpan] {
        spans.flatMap { span -> [UsageSpan] in
            guard span.start < end, span.end > start else { return [span] }
            var parts: [UsageSpan] = []
            if span.start < start { parts.append(UsageSpan(bundleID: span.bundleID, start: span.start, end: start)) }
            if span.end > end { parts.append(UsageSpan(bundleID: span.bundleID, start: end, end: span.end)) }
            return parts
        }
    }

    /// Groups the use inside `period` into blocks, leaving out time that `recorded` sessions already cover.
    /// A pause longer than `gap`, a recorded session, or a long stay in a different app starts a new block.
    /// Blocks with less than `minimum` seconds of use are left out.
    func blocks(in period: DateInterval, recorded: [DateInterval] = [], excluding excluded: Set<String> = [],
                minimum: TimeInterval = 300, gap: TimeInterval = 300) -> [UntrackedBlock] {
        var visible = spans.compactMap { span -> UsageSpan? in
            guard !excluded.contains(span.bundleID), span.end > period.start, span.start < period.end else { return nil }
            return UsageSpan(bundleID: span.bundleID, start: max(span.start, period.start), end: min(span.end, period.end))
        }
        let recorded = recorded.filter { $0.duration > 0 && $0.end > period.start && $0.start < period.end }
        for session in recorded { visible = Self.cut(visible, session.start, session.end) }

        var result: [UntrackedBlock] = []
        var main: String?
        for span in visible where span.seconds > 0 {
            let long = span.seconds >= minimum
            if let block = result.last, span.start.timeIntervalSince(block.end) <= gap,
               !recorded.contains(where: { $0.start < span.start && $0.end > block.end }),
               !(long && main != nil && main != span.bundleID) {
                let index = result.count - 1
                result[index].end = span.end
                if let app = block.apps.firstIndex(where: { $0.bundleID == span.bundleID }) {
                    result[index].apps[app].seconds += span.seconds
                } else { result[index].apps.append(.init(bundleID: span.bundleID, seconds: span.seconds)) }
                if long { main = span.bundleID }
            } else {
                result.append(UntrackedBlock(start: span.start, end: span.end, apps: [.init(bundleID: span.bundleID, seconds: span.seconds)]))
                main = long ? span.bundleID : nil
            }
        }
        return result.filter { $0.seconds >= minimum }.map { block in
            var block = block
            block.apps.sort { $0.seconds == $1.seconds ? $0.bundleID < $1.bundleID : $0.seconds > $1.seconds }
            return block
        }
    }
}

/// Turns presence samples into log entries. Pure, so it is tested with plain samples.
struct UsageRecorder: Equatable, Sendable {
    /// The lock screen and screen saver are not work.
    static let system: Set<String> = ["com.apple.loginwindow", "com.apple.ScreenSaver.Engine"]

    var log = UsageLog()
    /// Apps never logged, besides the ones excluded in settings.
    var ignored: Set<String> = system
    private var last: PresenceSample?
    private var away = false

    init(log: UsageLog = UsageLog(), ignored: Set<String> = []) {
        self.log = log
        self.ignored = Self.system.union(ignored)
    }

    mutating func observe(_ sample: PresenceSample, settings: PresenceSettings, unit: TimeInterval = 60) {
        let previous = last
        last = sample
        guard settings.recordUntracked, sample.runningTaskID == nil else { away = false; return }
        let idle = sample.idleSeconds.isFinite ? max(0, sample.idleSeconds) : 0
        if idle >= Double(settings.idlePauseMinutes) * unit {
            // Away since the last input: take back what was logged while waiting to find out.
            if !away { log.remove(from: sample.date.addingTimeInterval(-idle), to: sample.date) }
            away = true
            return
        }
        if away { away = false; return }
        guard let previous, previous.runningTaskID == nil, let app = previous.frontmostBundleID,
              !ignored.contains(app), !settings.excludedBundleIDs.contains(app) else { return }
        let step = sample.date.timeIntervalSince(previous.date)
        guard step > 0, step <= PresencePolicy.maximumStep else { return }
        log.record(app, from: previous.date, to: sample.date)
    }

    /// After sleep: the quiet minutes before the Mac fell asleep were not work.
    mutating func wake() {
        if let last, last.idleSeconds.isFinite, last.idleSeconds >= PresencePolicy.activeIdleLimit {
            log.remove(from: last.date.addingTimeInterval(-last.idleSeconds), to: last.date)
        }
        last = nil
        away = false
    }

    /// Starts over, for example after the log was deleted.
    mutating func clear() { log = UsageLog(); last = nil; away = false }
}
