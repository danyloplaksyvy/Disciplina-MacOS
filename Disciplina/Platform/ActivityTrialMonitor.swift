import AppKit
import Observation

/// Trial of judging activity by earlier answers and by what is on screen. It lists its guesses for review;
/// time reaches a task only when the person confirms it.
@MainActor @Observable
final class ActivityTrial {
    static let fileName = "Disciplina-trial.json"
    static let memoryName = "Disciplina-learned.json"
    static let retention: TimeInterval = 14 * 86_400
    /// The lock screen and screen saver are not activity.
    private static let system: Set<String> = ["com.apple.loginwindow", "com.apple.ScreenSaver.Engine"]
    typealias Judge = (ScreenReader.Target, [ActivityCandidate]) async -> ActivityDecision?

    private(set) var log: TrialLog
    private(set) var memory: ActivityMemory
    private(set) var status = JudgeStatus.unsupported
    private(set) var screenAllowed = false

    @ObservationIgnored private weak var store: TaskStore?
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private let memoryFile: URL?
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
        /// With a timer running: whose time it is, and the start of what is not noted yet.
        var timer: (subject: ActivitySubject, session: UUID, noted: Date)?
        let bundleID: String
        let title: String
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
        memoryFile = file?.deletingLastPathComponent().appendingPathComponent(Self.memoryName)
        let log = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(TrialLog.self, from: $0) } ?? TrialLog()
        self.log = log
        if let saved = memoryFile.flatMap({ try? Data(contentsOf: $0) }).flatMap({ try? JSONDecoder().decode(ActivityMemory.self, from: $0) }) { memory = saved }
        else {
            // The answers given before the app could learn.
            var memory = ActivityMemory()
            for entry in log.entries where entry.reviewed {
                guard let subject = ActivitySubject(entry.correction ?? entry.choice, items: store.items) else { continue }
                memory.learn(bundleID: entry.bundleID, title: entry.windowTitle, subject: subject, day: LocalDay(entry.start), review: entry.review ?? entry.id, now: entry.end)
            }
            self.memory = memory
        }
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
    /// because chats and assistants change their content under the same title. A window the person already
    /// answered for is not read at all. While a timer runs, only titles are looked at, to learn from.
    func observe(_ sample: PresenceSample, settings: PresenceSettings) {
        let gap = lastSample.map { sample.date.timeIntervalSince($0) } ?? 0
        lastSample = sample.date
        guard settings.judgeScreen else { stop(); return }
        if gap < 0 || gap > PresencePolicy.maximumStep { leave() }
        guard sample.idleSeconds < PresencePolicy.activeIdleLimit,
              let app = sample.frontmostBundleID, app != Bundle.main.bundleIdentifier,
              !Self.system.contains(app), !settings.excludedBundleIDs.contains(app) else { leave(); return }
        refreshStatus()
        if let taskID = sample.runningTaskID { learn(from: taskID, app: app, sample: sample, settings: settings); return }
        guard status == .ready, screenAllowed, let window = front(), window.bundleID == app,
              !ScreenPrivacy.isPrivate(bundleID: app, title: window.title) else { leave(); return }

        // Counters and spinners in titles change all the time; the words tell windows apart.
        let key = app + "|" + window.title.filter(\.isLetter)
        if current?.key != key {
            leave()
            current = Current(key: key, since: sample.date, seen: sample.date, bundleID: app, title: window.title)
            return
        }
        current!.seen = sample.date
        guard judging == nil, let store else { return }
        let wait = current!.judgedAt == nil ? 0.5 * unit : 3 * unit
        guard sample.date.timeIntervalSince(current!.judgedAt ?? current!.since) >= wait else { return }
        let start = current!.judgedAt ?? current!.since
        current!.judgedAt = sample.date
        if let known = recall(window, items: store.items, now: sample.date) {
            record(known, learned: true, window: window, key: key, start: start, now: sample.date)
            return
        }
        let calendar = LocalDay.calendar()
        let candidates = ActivityCandidate.pick(items: store.items, plannedToday: store.dailyPlan.today, inProgress: store.inProgress,
                                                goals: store.goals, completedSince: calendar.startOfDay(for: sample.date))
        let mixed = ActivityMemory.key(bundleID: app, title: window.title).map(memory.isMixed) ?? false
        judging = Task { [weak self] in
            let decision = await self?.judge(window, candidates)
            // Turned off or deleted meanwhile: nothing may be added.
            guard let self, !Task.isCancelled else { return }
            judging = nil
            guard var decision = decision ?? nil else { return }
            if mixed { decision.sure = false }
            record(decision, learned: nil, window: window, key: key, start: start, now: sample.date)
        }
    }

    private func record(_ decision: ActivityDecision, learned: Bool?, window: ScreenReader.Target, key: String, start: Date, now: Date) {
        // The window may have changed while the model was thinking.
        let same = current?.key == key
        let entry = TrialEntry(id: UUID(), start: start, end: same ? current!.seen : now, bundleID: window.bundleID,
                               windowTitle: String(window.title.prefix(200)), choice: decision.choice, sure: decision.sure, learned: learned)
        let id = log.add(entry, gap: 5 * unit)
        if same { current!.entry = id }
        log.prune(before: now.addingTimeInterval(-Self.retention))
        save()
    }

    private func recall(_ window: ScreenReader.Target, items: [TodoItem], now: Date) -> ActivityDecision? {
        guard let known = memory.recall(bundleID: window.bundleID, title: window.title, appName: window.appName) else { return nil }
        if let key = ActivityMemory.key(bundleID: window.bundleID, title: window.title) { memory.seen(key, now: now) }
        guard known.subject.kind == .task else { return ActivityDecision(choice: ActivityChoice(kind: known.subject.kind), sure: known.sure) }
        // Without a task to put it on, the screen has to say what this is now.
        guard let task = known.subject.task(on: LocalDay(now), items: items, calendar: LocalDay.calendar()) else { return nil }
        return ActivityDecision(choice: ActivityChoice(kind: .task, taskID: task.id, title: task.title), sure: known.sure)
    }

    /// Notes how long a window is in front while a task's timer runs. Only its title is used, never the screen.
    private func learn(from taskID: UUID, app: String, sample: PresenceSample, settings: PresenceSettings) {
        guard settings.learnFromTimers, screenAllowed, let store, let session = store.timer.running?.id,
              let task = store.items.first(where: { $0.id == taskID }), let window = front(), window.bundleID == app,
              !ScreenPrivacy.isPrivate(bundleID: app, title: window.title),
              let letters = ActivityMemory.key(bundleID: app, title: window.title) else { leave(); return }
        let key = "timer|\(session)|" + letters
        if current?.key != key {
            leave()
            current = Current(key: key, since: sample.date, seen: sample.date, timer: (ActivitySubject(task), session, sample.date), bundleID: app, title: window.title)
            return
        }
        current!.seen = sample.date
        if sample.date.timeIntervalSince(current!.timer!.noted) >= unit { noteTimer() }
    }

    /// A glance of less than 30 seconds says nothing.
    private func noteTimer() {
        guard let now = current, let timer = now.timer, now.seen.timeIntervalSince(now.since) >= 0.5 * unit else { return }
        let seconds = now.seen.timeIntervalSince(timer.noted)
        guard seconds > 0 else { return }
        current!.timer!.noted = now.seen
        memory.noteTimer(bundleID: now.bundleID, title: now.title, subject: timer.subject, session: timer.session, seconds: seconds, now: now.seen)
        memory.prune(now: now.seen)
        saveMemory()
    }

    /// Lets tests wait for a decision.
    func settle() async { await judging?.value }

    func stop() { leave(); judging?.cancel(); judging = nil }

    private func leave() {
        noteTimer()
        guard let current else { return }
        self.current = nil
        // What was reviewed is saved already and must not grow.
        guard let id = current.entry, let index = log.entries.firstIndex(where: { $0.id == id }), !log.entries[index].reviewed,
              current.seen > log.entries[index].end else { return }
        log.entries[index].end = current.seen
        save()
    }

    // MARK: Reviewing

    func entries(on day: LocalDay) -> [TrialEntry] {
        let calendar = LocalDay.calendar()
        guard !log.entries.isEmpty, let date = try? day.date(calendar: calendar),
              let period = calendar.dateInterval(of: .day, for: date) else { return [] }
        return log.entries(in: period)
    }

    func name(for bundleID: String) -> String {
        if let name = names[bundleID] { return name }
        let name = PresenceSettingsSection.name(for: bundleID)
        names[bundleID] = name
        return name
    }

    func review(of day: LocalDay, now: Date = Date()) -> DayReview {
        guard let store, !store.unavailable else { return DayReview(entries: [], items: [], sessions: [], day: day, now: now, calendar: LocalDay.calendar()) }
        return DayReview(entries: entries(on: day), items: store.items, sessions: store.sessions, day: day, now: now, calendar: LocalDay.calendar())
    }

    /// Records what these guesses really were: the time goes to the task, and the windows are remembered.
    /// Nothing changes when the time cannot be saved.
    @discardableResult func confirm(_ entries: [TrialEntry], as answer: ActivityChoice, on day: LocalDay, now: Date = Date()) -> Bool {
        guard let store, !store.unavailable, answer.kind != .unreadable else { return false }
        let calendar = LocalDay.calendar(), ids = Set(entries.map(\.id))
        let open = log.entries.filter { ids.contains($0.id) && !$0.reviewed }
        guard !open.isEmpty else { return false }
        let answer = DayReview.resolve(answer, items: store.items, day: day, calendar: calendar)
        guard let subject = ActivitySubject(answer, items: store.items) else { return false }
        var sessions: [UUID] = []
        if answer.kind == .task {
            guard let taskID = answer.taskID, store.items.contains(where: { $0.id == taskID }) else { return false }
            let stretches = DayReview.stretches(of: open, all: self.entries(on: day), sessions: store.sessions, now: now)
            if !stretches.isEmpty {
                guard let saved = store.saveDetected(taskID: taskID, stretches: stretches) else { return false }
                sessions = saved
            }
        }
        let review = UUID(), items = store.items
        log.review(ids, answer: answer, isRight: { entry in
            // Creating the suggested task confirms the suggestion.
            if entry.choice.kind == .newTask, let title = entry.choice.title, title == answer.title { return true }
            return ActivitySubject(entry.choice, items: items)?.isSame(as: subject) ?? false
        }, review: review, sessions: sessions)
        for entry in open {
            memory.learn(bundleID: entry.bundleID, title: entry.windowTitle, subject: subject, day: day, review: review, now: entry.end)
        }
        save(); saveMemory()
        return true
    }

    /// Takes a review back, with the time it saved and what was learned from it.
    @discardableResult func undo(_ review: DayReview.Done) -> Bool {
        guard let store, store.removeDetected(review.sessions) else { return false }
        log.undoReview(review.id); memory.unlearn(review: review.id)
        save(); saveMemory()
        return true
    }

    func forget(_ window: String) { memory.forget(window); saveMemory() }
    func forgetAll() { if let seen = current?.seen { current!.timer?.noted = seen }; memory = ActivityMemory(); saveMemory() }
    func deleteLog() { stop(); log = TrialLog(); save() }

    private func save() { write(log, to: file) }
    private func saveMemory() { write(memory, to: memoryFile) }
    private func write(_ value: some Encodable, to file: URL?) {
        guard let file, let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
