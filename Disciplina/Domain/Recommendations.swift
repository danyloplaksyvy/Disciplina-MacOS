import Foundation

/// One piece of advice, worked out by fixed rules from recorded data.
struct Recommendation: Identifiable, Equatable {
    /// In order of importance.
    enum Kind: String, Codable, CaseIterable, Sendable {
        case overdue, finished, behind, short, stalled, leftover, unlinked, untyped, undated
    }
    enum Action: Equatable {
        case openGoal(UUID), plan(UUID), linkGoal([UUID]), setType([UUID])
    }
    let kind: Kind
    /// What it is about: a goal, or the same task across days.
    let subject: String
    let title: String
    let reason: String
    let action: Action

    /// These ask for the same thing, so dismissing one hides them all.
    var id: String { "\([.behind, .short, .stalled].contains(kind) ? "progress" : kind.rawValue):\(subject)" }

    static let limit = 3
    static let stalledAfter = 7
    static let recentDays = 7
    static let notableTime: Int64 = 2 * 60 * 60 * 1000

    /// The most important advice first, at most one per goal or task.
    static func make(_ data: ProgressData, history: AdviceHistory = AdviceHistory(), limit: Int = Self.limit) -> [Recommendation] {
        var subjects = Set<String>(), planned = Set<UUID>(), result: [Recommendation] = []
        for item in candidates(data) where !history.hides(item, at: data.now) {
            guard result.count < limit, !subjects.contains(item.subject) else { continue }
            if case .plan(let id) = item.action { guard planned.insert(id).inserted else { continue } }
            subjects.insert(item.subject)
            result.append(item)
        }
        return result
    }

    private static func candidates(_ data: ProgressData) -> [Recommendation] {
        let open = data.tasks.filter { $0.deletedAt == nil && !$0.isCompleted }
        let paces = GoalPace.all(data)
        var found: [Kind: [(rank: Int64, item: Recommendation)]] = [:]
        func add(_ kind: Kind, _ subject: String, rank: Int64, _ title: String, _ reason: String, _ action: Action) {
            found[kind, default: []].append((rank, Recommendation(kind: kind, subject: subject, title: title, reason: reason, action: action)))
        }
        func count(_ value: Int, _ noun: String) -> String { GoalPace.counted(value, noun) }

        for pace in paces {
            let goal = pace.goal, id = goal.id, subject = id.uuidString
            let linked = open.filter { $0.goalID == id }
            let busy = pace.progressedToday || linked.contains { $0.plannedDay == data.today }
            /// Asks to plan the next linked task, or to open the goal when no task can be planned.
            func progress(_ kind: Kind, rank: Int, _ reason: String) {
                guard !busy, !pace.isRestDay else { return }
                if let task = next(linked, today: data.today) {
                    add(kind, subject, rank: Int64(rank), "Plan “\(task.title)” for today", reason, .plan(task.id))
                } else {
                    add(kind, subject, rank: Int64(rank), "Move “\(goal.title)” forward today", reason + " It has no open task to plan.", .openGoal(id))
                }
            }
            func weekly(_ missing: Int64) {
                let target = DurationText.concise(Int64(goal.weeklyMinutes ?? 0) * 60_000)
                progress(.short, rank: Int(missing / 60_000), "“\(goal.title)” has \(DurationText.concise(pace.weekMilliseconds)) of \(target) this week, \(DurationText.concise(missing)) behind an even week.")
            }
            switch pace.state {
            case .overdue(let days):
                let left = if let measure = pace.measure {
                    measure.measure.kind == .number ? ", with \(measure.remaining.formatted()) of \(measure.measure.amount(measure.target)) left" : ""
                } else { pace.count == 0 ? "" : ", with \(pace.remaining) of \(count(pace.count, "milestone")) left" }
                add(.overdue, subject, rank: Int64(days), "“\(goal.title)” passed its target date",
                    "It was due \(count(days, "day")) ago\(left). Set a new date or mark it achieved.", .openGoal(id))
            case .finished:
                add(.finished, subject, rank: 0, "“\(goal.title)” looks finished",
                    pace.measure.map { "You reached \($0.measure.amount($0.target)). Mark it achieved." } ?? (pace.count == 1 ? "Its milestone is done. Mark it achieved." : "All \(pace.count) milestones are done. Mark it achieved."), .openGoal(id))
            case .behind(let missing):
                progress(.behind, rank: missing, "“\(goal.title)” is \(count(missing, "milestone")) behind: \(pace.completed) of \(pace.count) done, \(pace.daysLeftText ?? "").")
            case .short(let amount, let days):
                progress(.behind, rank: days, "“\(goal.title)” is \(pace.measure?.measure.amount(amount) ?? "") behind, about \(count(days, "day")): \(pace.measure?.text ?? ""), \(pace.daysLeftText ?? "").")
            case .missed(let days):
                progress(.behind, rank: days, "You missed “\(goal.title)” on its last \(count(days, "day")).")
            case .reached: break
            case .noMilestones, .noDate, .onPace:
                if let short = pace.weekShort { weekly(short) }
                if pace.activeDaysSinceProgress >= stalledAfter {
                    progress(.stalled, rank: pace.daysSinceProgress, "“\(goal.title)” has had no progress for \(count(pace.daysSinceProgress, "day")).")
                }
                if pace.state == .noDate {
                    let left = pace.measure.map { $0.measure.amount($0.remaining) } ?? count(pace.remaining, "milestone")
                    add(.undated, subject, rank: Int64(pace.measure?.remaining ?? pace.remaining), "Set a target date for “\(goal.title)”",
                        "It has \(left) left. With a date, you can see if you’re on pace.", .openGoal(id))
                }
            }
        }

        if !data.tasks.contains(where: { $0.deletedAt == nil && $0.plannedDay == data.today }) {
            let left = open.filter { $0.plannedDay.map { $0 < data.today } ?? false }
                .sorted { $0.plannedDay == $1.plannedDay ? DailyPlan.ordered($0, $1) : $0.plannedDay! > $1.plannedDay! }
            if let first = left.first {
                add(.leftover, "task:\(first.id.uuidString)", rank: 0, "Move “\(first.title)” to today",
                    "\(left.count == 1 ? "It is" : "\(left.count) tasks are") unfinished from earlier days, and nothing is planned for today.", .plan(first.id))
            }
        }

        // The same work often comes back as a new task each day, so time is added up by series or title.
        let recent = data.entries(on: (0..<recentDays).map { data.today.adding(-$0, calendar: data.calendar) })
        let time = Dictionary(grouping: recent, by: \.taskID).mapValues(\.milliseconds)
        for (key, tasks) in Dictionary(grouping: data.tasks.filter { $0.deletedAt == nil }, by: groupKey) {
            let total = tasks.reduce(Int64(0)) { let sum = $0.addingReportingOverflow(time[$1.id] ?? 0); return sum.overflow ? .max : sum.partialValue }
            guard total >= notableTime, let latest = tasks.max(by: { $0.createdAt < $1.createdAt }) else { continue }
            let spent = "It took \(DurationText.concise(total)) in the last \(recentDays) days"
            // Linking changes only new time, so there must be an open task to link.
            let linkable = tasks.filter { !$0.isCompleted && $0.goalID == nil && $0.taskType != .leisure }
            if !linkable.isEmpty, !paces.isEmpty {
                add(.unlinked, key, rank: total, "Link “\(latest.title)” to a goal?", "\(spent) but counts toward no goal. New time will.", .linkGoal(linkable.map(\.id)))
            }
            let untyped = tasks.filter { $0.taskType == nil && (!$0.isCompleted || time[$0.id] != nil) }
            if untyped.contains(where: { time[$0.id] != nil }) {
                add(.untyped, key, rank: total, "Is “\(latest.title)” work or leisure?", "\(spent) and has no type, so your totals can’t show it.", .setType(untyped.map(\.id)))
            }
        }

        return Kind.allCases.flatMap { kind in
            (found[kind] ?? []).sorted { $0.rank == $1.rank ? $0.item.subject < $1.item.subject : $0.rank > $1.rank }.map(\.item)
        }
    }

    /// The task to continue with: one in progress, else the first in the list. Tasks planned for later stay there.
    private static func next(_ tasks: [TodoItem], today: LocalDay) -> TodoItem? {
        let ready = tasks.filter { ($0.plannedDay ?? $0.scheduledDay ?? today) <= today }.sorted(by: TodoItem.listOrdered)
        return ready.first { $0.status == .inProgress } ?? ready.first
    }

    private static func groupKey(_ task: TodoItem) -> String {
        "task:" + (task.seriesID?.uuidString ?? task.title.trimmingCharacters(in: .whitespaces).lowercased())
    }
}

/// What the person did with earlier advice, so unwanted advice shows up less.
struct AdviceHistory: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let id: String
        let kind: Recommendation.Kind
        let date: Date
        let used: Bool
    }
    static let day: TimeInterval = 86_400
    private(set) var entries: [Entry] = []
    /// The day the daily notification was last sent.
    var notifiedOn: LocalDay?

    mutating func record(_ item: Recommendation, used: Bool, at date: Date) {
        entries.removeAll { date.timeIntervalSince($0.date) > 60 * Self.day }
        entries.append(Entry(id: item.id, kind: item.kind, date: date, used: used))
    }
    mutating func showAll() { entries = [] }

    func hides(_ item: Recommendation, at date: Date) -> Bool {
        if let last = entries.last(where: { $0.id == item.id && !$0.used }), date.timeIntervalSince(last.date) < 7 * Self.day { return true }
        // Three dismissals of a kind within 30 days, with no use in between, hide the kind for 30 days.
        let history = entries.filter { $0.kind == item.kind }
        let dismissed = history.suffix(from: history.lastIndex(where: \.used).map { $0 + 1 } ?? 0).suffix(3)
        guard dismissed.count == 3, let first = dismissed.first, let last = dismissed.last else { return false }
        return last.date.timeIntervalSince(first.date) <= 30 * Self.day && date.timeIntervalSince(last.date) < 30 * Self.day
    }
}
