import Foundation
import Observation

/// Offers the current recommendations, remembers what was done with them, and sends the top one as a notification once a day.
@MainActor @Observable
final class AdviceMonitor {
    static let key = "adviceHistory"
    /// Active seconds in a day before the notification, in settings seconds.
    static let notifyAfter: TimeInterval = 10 * 60
    static let earliestHour = 6
    /// Without advice to send, how long to wait before looking again.
    static let retryAfter: TimeInterval = 5 * 60

    enum Target: Equatable { case overview, goal(UUID) }

    private(set) var history: AdviceHistory
    @ObservationIgnored private weak var store: TaskStore?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let unit: TimeInterval
    @ObservationIgnored private let calendar: () -> Calendar
    @ObservationIgnored private let send: (Recommendation) -> Void
    /// The advice in the notification, for its buttons.
    @ObservationIgnored private(set) var sent: Recommendation?
    @ObservationIgnored private var activeSeconds: TimeInterval = 0
    @ObservationIgnored private var last: Date?
    @ObservationIgnored private var day: LocalDay?
    @ObservationIgnored private var nextLook: Date?
    /// Shows the main window on a page.
    @ObservationIgnored var open: ((Target) -> Void)?

    init(store: TaskStore, defaults: UserDefaults, now: @escaping () -> Date = Date.init, unit: TimeInterval = 60,
         calendar: @escaping () -> Calendar = AdviceMonitor.weekCalendar, send: @escaping (Recommendation) -> Void = { _ in }) {
        self.store = store
        self.defaults = defaults
        self.now = now
        self.unit = unit
        self.calendar = calendar
        self.send = send
        history = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(AdviceHistory.self, from: $0) } ?? AdviceHistory()
    }

    /// Gregorian days, with weeks as the person's region starts them.
    nonisolated static func weekCalendar() -> Calendar {
        var value = LocalDay.calendar()
        value.firstWeekday = Calendar.current.firstWeekday
        value.minimumDaysInFirstWeek = Calendar.current.minimumDaysInFirstWeek
        return value
    }

    /// Nil while the data cannot be trusted.
    func data() -> ProgressData? {
        guard let store, !store.unavailable else { return nil }
        return ProgressData(tasks: store.items, goals: store.goals, milestones: store.milestones, goalEntries: store.goalEntries, activity: store.activity, now: now(), calendar: calendar())
    }

    func current(_ data: ProgressData) -> [Recommendation] { Recommendation.make(data, history: history) }

    // MARK: Actions

    /// Does what the advice says. `goalID` and `type` answer the advice that asks for a choice.
    @discardableResult
    func perform(_ item: Recommendation, goalID: UUID? = nil, type: TaskType? = nil) -> Bool {
        guard let store, !store.unavailable else { return false }
        switch item.action {
        case .openGoal(let id): open?(.goal(id))
        case .plan(let id): guard store.planToday(id) else { return false }
        case .linkGoal(let ids):
            guard let goalID, ids.allSatisfy({ store.assignGoal(taskID: $0, goalID: goalID) }) else { return false }
        case .setType(let ids):
            guard let type, ids.allSatisfy({ store.setType(taskID: $0, type: type) }) else { return false }
        }
        record(item, used: true)
        return true
    }

    func dismiss(_ item: Recommendation) { record(item, used: false) }

    func showHidden() {
        history.showAll()
        save()
    }

    private func record(_ item: Recommendation, used: Bool) {
        history.record(item, used: used, at: now())
        save()
    }
    private func save() { if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: Self.key) } }

    // MARK: Daily notification

    func observe(_ sample: PresenceSample, settings: PresenceSettings) {
        let step = last.map { min(max(0, sample.date.timeIntervalSince($0)), PresencePolicy.maximumStep) } ?? 0
        last = sample.date
        let calendar = calendar(), today = LocalDay(sample.date, calendar: calendar)
        if day != today { day = today; activeSeconds = 0; nextLook = nil }
        guard settings.dailyAdvice, history.notifiedOn != today else { return }
        let app = sample.frontmostBundleID
        guard sample.idleSeconds < PresencePolicy.activeIdleLimit, !(app.map(settings.excludedBundleIDs.contains) ?? false) else { return }
        activeSeconds += step
        // While Disciplina is in front, the same advice is already on its first page.
        guard activeSeconds >= Self.notifyAfter * unit / 60, app != Bundle.main.bundleIdentifier,
              calendar.component(.hour, from: sample.date) >= Self.earliestHour,
              nextLook.map({ sample.date >= $0 }) ?? true else { return }
        guard let data = data(), let item = current(data).first else {
            nextLook = sample.date + Self.retryAfter * unit / 60
            return
        }
        sent = item
        history.notifiedOn = today
        save()
        send(item)
    }

    /// The notification's button, or a click on the notification itself.
    func answerNotification(_ action: NotificationService.Action?) {
        let item = sent
        sent = nil
        switch (action, item?.action) {
        // The task may have been finished or deleted since; then the page shows what is current.
        case (.plan, .plan(let id)) where store?.items.contains { $0.id == id && !$0.isCompleted } ?? false:
            if let item, !perform(item) { open?(.overview) }
        case (.open, .openGoal(let id)) where store?.goals.contains { $0.id == id } ?? false:
            if let item { perform(item) }
        default: open?(.overview)
        }
    }
}
