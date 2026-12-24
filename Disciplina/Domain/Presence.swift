import Foundation

/// Preferences for idle auto-pause and the "no timer running" reminder.
struct PresenceSettings: Equatable, Codable, Sendable {
    static let idleRange = 1...60
    static let nudgeRange = 5...60
    static let retentionRange = 1...30
    static let key = "presenceSettings"

    var idlePauseEnabled = true
    var idlePauseMinutes = 5
    var nudgeEnabled = true
    var nudgeMinutes = 10
    /// While one of these apps is in front there are no reminders and no idle pause.
    var excludedBundleIDs: [String] = []
    /// Log which app is in front while no timer runs, to review and assign later.
    var recordUntracked = true
    var retentionDays = 14

    var normalized: Self {
        var value = self
        value.idlePauseMinutes = min(max(idlePauseMinutes, Self.idleRange.lowerBound), Self.idleRange.upperBound)
        value.nudgeMinutes = min(max(nudgeMinutes, Self.nudgeRange.lowerBound), Self.nudgeRange.upperBound)
        value.retentionDays = min(max(retentionDays, Self.retentionRange.lowerBound), Self.retentionRange.upperBound)
        var seen = Set<String>()
        value.excludedBundleIDs = excludedBundleIDs.filter { !$0.isEmpty && seen.insert($0).inserted }
        return value
    }

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key), let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value.normalized
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(normalized) { defaults.set(data, forKey: Self.key) }
    }
}

// Settings saved by an earlier version lack the newer keys; keep the rest instead of falling back to defaults.
extension PresenceSettings {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        idlePauseEnabled = try values.decodeIfPresent(Bool.self, forKey: .idlePauseEnabled) ?? idlePauseEnabled
        idlePauseMinutes = try values.decodeIfPresent(Int.self, forKey: .idlePauseMinutes) ?? idlePauseMinutes
        nudgeEnabled = try values.decodeIfPresent(Bool.self, forKey: .nudgeEnabled) ?? nudgeEnabled
        nudgeMinutes = try values.decodeIfPresent(Int.self, forKey: .nudgeMinutes) ?? nudgeMinutes
        excludedBundleIDs = try values.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? excludedBundleIDs
        recordUntracked = try values.decodeIfPresent(Bool.self, forKey: .recordUntracked) ?? recordUntracked
        retentionDays = try values.decodeIfPresent(Int.self, forKey: .retentionDays) ?? retentionDays
    }
}

/// One look at the Mac: seconds since the last keyboard or mouse input and the app in front.
struct PresenceSample: Equatable, Sendable {
    var date: Date
    var idleSeconds: Double
    var frontmostBundleID: String?
    var runningTaskID: UUID?
}

enum PresenceEvent: Equatable, Sendable {
    /// Pause the running timer, ending it at the last input.
    case idlePause(lastInputAt: Date)
    /// Input resumed after an idle pause.
    case returnedFromIdle
    /// The person has been working with no timer running.
    case nudge(bundleID: String?)
    /// A shown reminder no longer applies.
    case clearNudge
}

/// Decides when to pause for idleness and when to remind. Pure, so it is tested with plain samples.
struct PresencePolicy: Equatable, Sendable {
    /// Idle below this counts as using the Mac.
    static let activeIdleLimit: Double = 60
    /// Idle at or above this ends a working streak.
    static let streakResetIdle: Double = 120
    /// The longest gap between samples that still counts as continuous use.
    static let maximumStep: TimeInterval = 30
    static let snoozeInterval: TimeInterval = 30 * 60
    /// How long an app must be in front while a task is timed before it suggests that task.
    static let rememberAfter: TimeInterval = 120

    var settings: PresenceSettings
    /// Seconds per settings "minute". Debug builds can shorten it to check the behaviour quickly.
    var unit: TimeInterval = 60
    /// The task last timed for a while in each app, by bundle identifier.
    var memory: [String: UUID] = [:]
    private(set) var activeSeconds: TimeInterval = 0
    private(set) var nudged = false
    private(set) var snoozedUntil: Date?
    private(set) var awaitingReturn = false
    private var appStreak: AppStreak?
    private var last: Date?
    private var lastIdle: Double?

    private struct AppStreak: Equatable, Sendable {
        let bundleID: String
        let taskID: UUID
        var seconds: TimeInterval
    }

    init(settings: PresenceSettings = PresenceSettings(), memory: [String: UUID] = [:], unit: TimeInterval = 60) {
        self.settings = settings.normalized
        self.memory = memory
        self.unit = unit
    }

    mutating func observe(_ sample: PresenceSample) -> [PresenceEvent] {
        let step = last.map { min(max(0, sample.date.timeIntervalSince($0)), Self.maximumStep) } ?? 0
        last = sample.date
        let idle = sample.idleSeconds.isFinite ? max(0, sample.idleSeconds) : 0
        let active = idle < Self.activeIdleLimit
        let excluded = sample.frontmostBundleID.map(settings.excludedBundleIDs.contains) ?? false
        var events: [PresenceEvent] = []
        // Seconds since the last input only go down when there was new input.
        let resumed = lastIdle.map { idle + 0.5 < $0 } ?? false
        lastIdle = idle

        if awaitingReturn && resumed {
            awaitingReturn = false
            events.append(.returnedFromIdle)
        }

        if let taskID = sample.runningTaskID {
            activeSeconds = 0
            if nudged { nudged = false; events.append(.clearNudge) }
            remember(app: sample.frontmostBundleID, task: taskID, step: active ? step : 0)
            if settings.idlePauseEnabled, !awaitingReturn, !excluded, idle >= Double(settings.idlePauseMinutes) * unit {
                awaitingReturn = true
                events.append(.idlePause(lastInputAt: sample.date.addingTimeInterval(-idle)))
            }
            return events
        }

        appStreak = nil
        if !settings.nudgeEnabled {
            activeSeconds = 0
            if nudged { nudged = false; events.append(.clearNudge) }
            return events
        }
        if idle >= Self.streakResetIdle { activeSeconds = 0 }
        else if active && !excluded { activeSeconds += step }
        if !nudged, !excluded, activeSeconds >= Double(settings.nudgeMinutes) * unit,
           snoozedUntil.map({ sample.date >= $0 }) ?? true {
            nudged = true
            snoozedUntil = nil
            events.append(.nudge(bundleID: sample.frontmostBundleID))
        }
        return events
    }

    /// "Not now": hide the reminder and wait before reminding again.
    mutating func snooze(at date: Date) {
        nudged = false
        activeSeconds = 0
        snoozedUntil = date.addingTimeInterval(Self.snoozeInterval * unit / 60)
    }

    /// Withdraws a reminder that was not shown; it fires again while the streak still qualifies.
    mutating func retractNudge() { nudged = false }

    /// The person said which task this app was used for.
    mutating func learn(app bundleID: String, task taskID: UUID) { memory[bundleID] = taskID }

    /// After sleep or a settings change, start counting again from nothing.
    mutating func reset() {
        activeSeconds = 0
        appStreak = nil
        last = nil
    }

    private mutating func remember(app bundleID: String?, task taskID: UUID, step: TimeInterval) {
        guard let bundleID else { appStreak = nil; return }
        if appStreak?.bundleID == bundleID && appStreak?.taskID == taskID { appStreak!.seconds += step }
        else { appStreak = AppStreak(bundleID: bundleID, taskID: taskID, seconds: step) }
        if appStreak!.seconds >= Self.rememberAfter { memory[bundleID] = taskID }
    }
}

enum NudgeSuggestion {
    /// The task to offer: the last one timed in this app, then today's plan, then one in progress.
    static func pick(bundleID: String?, memory: [String: UUID], items: [TodoItem],
                     plannedToday: [TodoItem], inProgress: [TodoItem]) -> TodoItem? {
        func usable(_ task: TodoItem) -> Bool { task.deletedAt == nil && !task.isCompleted }
        if let bundleID, let id = memory[bundleID], let task = items.first(where: { $0.id == id }), usable(task) { return task }
        if let task = plannedToday.first(where: usable) { return task }
        return inProgress.first(where: usable)
    }
}
