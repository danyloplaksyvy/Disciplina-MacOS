import AppKit
import Observation

/// Trial of judging activity by what is on screen. It lists its decisions for review and records nothing on tasks.
@MainActor @Observable
final class ActivityTrial {
    static let fileName = "Disciplina-trial.json"
    static let retention: TimeInterval = 14 * 86_400
    /// The lock screen and screen saver are not activity.
    private static let system: Set<String> = ["com.apple.loginwindow", "com.apple.ScreenSaver.Engine"]
    typealias Judge = (ScreenReader.Target, [ActivityCandidate]) async -> ActivityDecision?

    private(set) var log: TrialLog
    private(set) var status = JudgeStatus.unsupported
    private(set) var screenAllowed = false

    @ObservationIgnored private weak var store: TaskStore?
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private let unit: TimeInterval
    @ObservationIgnored private let front: () -> ScreenReader.Target?
    @ObservationIgnored private let judge: Judge
    @ObservationIgnored private let readiness: () -> (JudgeStatus, Bool)
    @ObservationIgnored private var current: Current?
    @ObservationIgnored private var judging: Task<Void, Never>?
    @ObservationIgnored private var lastSample: Date?
    @ObservationIgnored private var names: [String: String] = [:]

    private struct Current {
        let key: String
        let since: Date
        var seen: Date
        var judgedAt: Date?
        var entry: UUID?
    }

    init(store: TaskStore, file: URL?, unit: TimeInterval,
         front: @escaping () -> ScreenReader.Target? = { ScreenReader.frontWindow() },
         judge: @escaping Judge = ActivityTrial.judgeScreen,
         readiness: @escaping () -> (JudgeStatus, Bool) = { (.current, ScreenReader.isAllowed) }) {
        self.store = store
        self.file = file
        self.unit = unit
        self.front = front
        self.judge = judge
        self.readiness = readiness
        log = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(TrialLog.self, from: $0) } ?? TrialLog()
    }

    /// Reads the window and asks the model. The text exists only inside this call.
    static func judgeScreen(_ target: ScreenReader.Target, _ candidates: [ActivityCandidate]) async -> ActivityDecision? {
        guard #available(macOS 26, *), let screen = try? await ScreenReader.read(target) else { return nil }
        return await ActivityJudge.shared.decide(screen, candidates: candidates)
    }

    func refreshStatus() {
        let (status, allowed) = readiness()
        if self.status != status { self.status = status }
        if screenAllowed != allowed { screenAllowed = allowed }
    }

    // MARK: Watching

    /// Called with every presence sample. A window is judged after 30 s in front, and again every 3 min,
    /// because chats and assistants change their content under the same title.
    func observe(_ sample: PresenceSample, settings: PresenceSettings) {
        let gap = lastSample.map { sample.date.timeIntervalSince($0) } ?? 0
        lastSample = sample.date
        guard settings.judgeScreen else { stop(); return }
        if gap < 0 || gap > PresencePolicy.maximumStep { leave() }
        guard sample.runningTaskID == nil, sample.idleSeconds < PresencePolicy.activeIdleLimit,
              let app = sample.frontmostBundleID, app != Bundle.main.bundleIdentifier,
              !Self.system.contains(app), !settings.excludedBundleIDs.contains(app) else { leave(); return }
        refreshStatus()
        guard status == .ready, screenAllowed, let window = front(), window.bundleID == app,
              !ScreenPrivacy.isPrivate(bundleID: app, title: window.title) else { leave(); return }

        // Counters and spinners in titles change all the time; the words tell windows apart.
        let key = app + "|" + window.title.filter(\.isLetter)
        if current?.key != key {
            leave()
            current = Current(key: key, since: sample.date, seen: sample.date)
            return
        }
        current!.seen = sample.date
        guard judging == nil, let store else { return }
        let wait = current!.judgedAt == nil ? 0.5 * unit : 3 * unit
        guard sample.date.timeIntervalSince(current!.judgedAt ?? current!.since) >= wait else { return }
        let start = current!.judgedAt ?? current!.since
        current!.judgedAt = sample.date
        let candidates = ActivityCandidate.pick(items: store.items, plannedToday: store.dailyPlan.today,
                                                inProgress: store.inProgress)
        judging = Task { [weak self] in
            let decision = await self?.judge(window, candidates)
            // Turned off or deleted meanwhile: nothing may be added.
            guard let self, !Task.isCancelled else { return }
            judging = nil
            guard let decision = decision ?? nil else { return }
            // The window may have changed while the model was thinking.
            let same = current?.key == key
            let entry = TrialEntry(id: UUID(), start: start, end: same ? current!.seen : sample.date, bundleID: app,
                                   windowTitle: String(window.title.prefix(200)), choice: decision.choice, sure: decision.sure)
            let id = log.add(entry, gap: 5 * unit)
            if same { current!.entry = id }
            log.prune(before: sample.date.addingTimeInterval(-Self.retention))
            save()
        }
    }

    /// Lets tests wait for a decision.
    func settle() async { await judging?.value }

    func stop() { leave(); judging?.cancel(); judging = nil }

    private func leave() {
        guard let current else { return }
        self.current = nil
        guard let id = current.entry, let index = log.entries.firstIndex(where: { $0.id == id }),
              current.seen > log.entries[index].end else { return }
        log.entries[index].end = current.seen
        save()
    }

    // MARK: Reviewing

    func entries(on day: LocalDay) -> [TrialEntry] {
        let calendar = LocalDay.calendar()
        guard !log.entries.isEmpty, let date = try? day.date(calendar: calendar),
              let period = calendar.dateInterval(of: .day, for: date) else { return [] }
        return log.entries(in: period).reversed()
    }

    func name(for bundleID: String) -> String {
        if let name = names[bundleID] { return name }
        let name = PresenceSettingsSection.name(for: bundleID)
        names[bundleID] = name
        return name
    }

    func review(_ id: UUID, correction: ActivityChoice? = nil) { log.review(id, correction: correction); save() }
    func undoReview(_ id: UUID) { log.undoReview(id); save() }
    func deleteLog() { stop(); log = TrialLog(); save() }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(log) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
