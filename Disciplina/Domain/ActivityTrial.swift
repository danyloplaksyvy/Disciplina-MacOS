import Foundation

/// What an activity was judged to be.
struct ActivityChoice: Hashable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case task, leisure, newTask, unreadable }
    var kind: Kind
    var taskID: UUID?
    /// The task's title when it was judged, or the suggested title of a new task.
    var title: String?

    static let leisure = Self(kind: .leisure)
    static let unreadable = Self(kind: .unreadable)
}

struct ActivityDecision: Equatable, Sendable {
    var choice: ActivityChoice
    /// Every way of asking gave the same answer. The model's own confidence is not usable.
    var sure: Bool
}

/// A task the judge can pick.
struct ActivityCandidate: Equatable, Sendable {
    let id: UUID
    let title: String
    var goal: String? = nil

    /// Planned tasks first, then those in progress, then the latest changed. The model has a small context.
    /// Tasks completed on `day` stay possible: ticking a task does not end the work on it.
    static func pick(items: [TodoItem], plannedToday: [TodoItem], inProgress: [TodoItem], goals: [Goal] = [], completedSince: Date = .distantFuture, limit: Int = 20) -> [Self] {
        var seen = Set<String>()
        let goalTitles = Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0.title) })
        return Array((plannedToday + inProgress + items.sorted { $0.updatedAt > $1.updatedAt })
            .filter { $0.deletedAt == nil && $0.completedAt.map { $0 >= completedSince } != false && seen.insert($0.title.prefix(100).lowercased()).inserted }
            .prefix(limit)
            .map { Self(id: $0.id, title: String($0.title.prefix(100)), goal: $0.goalID.flatMap { goalTitles[$0] }) })
    }
}

/// Windows that are never read.
enum ScreenPrivacy {
    static let apps: Set<String> = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.apple.systempreferences",
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.lastpass.LastPass",
        "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc", "me.proton.pass.electron", "in.sinew.Enpass-Desktop"
    ]
    private static let words: Set<String> = [
        "incognito", "inprivate", "password", "passwords", "passcode", "bank", "banking", "paypal", "checkout", "login", "signin"
    ]
    private static let phrases = ["private browsing", "sign in", "log in", "credit card"]

    /// Judged by the title alone, so nothing else of a private window is looked at.
    static func isPrivate(bundleID: String, title: String) -> Bool {
        let parts = title.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        // Whole words only: "Design inspiration" is not "sign in".
        let spaced = " " + parts.joined(separator: " ") + " "
        return apps.contains(bundleID) || parts.contains(where: words.contains) || phrases.contains { spaced.contains(" \($0) ") }
    }
}

/// One judged stretch of activity, kept for review. The window's text is not part of it.
struct TrialEntry: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let start: Date
    var end: Date
    let bundleID: String
    let windowTitle: String
    let choice: ActivityChoice
    let sure: Bool
    var reviewed = false
    /// What it really was, when the decision was wrong.
    var correction: ActivityChoice?
    /// True when it came from earlier answers or timers instead of the screen.
    var learned: Bool?
    /// Shared by everything reviewed with one click, with the sessions that click saved.
    var review: UUID?
    var sessions: [UUID]?

    var interval: DateInterval { DateInterval(start: start, end: max(start, end)) }

    var isRight: Bool? { reviewed ? correction == nil : nil }
}

struct TrialLog: Equatable, Codable, Sendable {
    var entries: [TrialEntry] = []

    struct Score: Equatable { var right = 0; var total = 0 }

    /// Sure guesses must reach this before anything is recorded without asking.
    static let neededReviews = 50, neededShare = 0.95

    /// How many reviewed guesses were right. Only guesses that automatic recording could act on count: tasks and leisure.
    /// A window counts once a day, and only if all of that day's guesses for it were right.
    func score(sure: Bool, calendar: Calendar = LocalDay.calendar()) -> Score {
        var windows: [String: Bool] = [:]
        for entry in entries where entry.sure == sure && [.task, .leisure].contains(entry.choice.kind) {
            guard let right = entry.isRight else { continue }
            let window = ActivityMemory.key(bundleID: entry.bundleID, title: entry.windowTitle) ?? entry.bundleID
            let key = "\(LocalDay(entry.start, calendar: calendar).ordinal)|\(window)"
            windows[key] = (windows[key] ?? true) && right
        }
        return Score(right: windows.values.filter { $0 }.count, total: windows.count)
    }

    /// How far the guesses are from being good enough to act on without asking.
    var progress: String {
        let sure = score(sure: true), check = score(sure: false)
        guard sure.total + check.total > 0 else { return "Your answers teach the app which windows belong to which task." }
        guard sure.total > 0 else { return "Unsure guesses: \(check.right) of \(check.total) right. None was sure yet." }
        let right = "Sure guesses: \(sure.right) of \(sure.total) right."
        if sure.total < Self.neededReviews { return right + " \(Self.neededReviews - sure.total) more reviews until they can be judged for automatic recording." }
        return right + (Double(sure.right) >= Self.neededShare * Double(sure.total) ? " That is enough for automatic recording, planned for a later version." : " Automatic recording needs 95%.")
    }

    /// Guesses belong to the day they started on, so one over midnight is reviewed once.
    func entries(in period: DateInterval) -> [TrialEntry] {
        entries.filter { $0.start >= period.start && $0.start < period.end }
    }

    /// Continues the last entry when the same window was judged the same way again.
    mutating func add(_ entry: TrialEntry, gap: TimeInterval) -> UUID {
        if let last = entries.last, !last.reviewed, last.bundleID == entry.bundleID, last.windowTitle == entry.windowTitle,
           last.choice == entry.choice, last.sure == entry.sure, last.learned == entry.learned, entry.start.timeIntervalSince(last.end) <= gap {
            entries[entries.count - 1].end = max(last.end, entry.end)
            return last.id
        }
        entries.append(entry)
        return entry.id
    }

    /// Reviews guesses together. `answer` is what they really were.
    mutating func review(_ ids: Set<UUID>, answer: ActivityChoice, isRight: (TrialEntry) -> Bool, review: UUID, sessions: [UUID]) {
        for index in entries.indices where ids.contains(entries[index].id) && !entries[index].reviewed {
            entries[index].reviewed = true
            entries[index].correction = isRight(entries[index]) ? nil : answer
            entries[index].review = review; entries[index].sessions = sessions
        }
    }

    /// Takes back one review. Reviews made before 1.9.0 go by the guess's own id.
    mutating func undoReview(_ id: UUID) {
        for index in entries.indices where entries[index].reviewed && (entries[index].review ?? entries[index].id) == id {
            entries[index].reviewed = false; entries[index].correction = nil
            entries[index].review = nil; entries[index].sessions = nil
        }
    }

    mutating func prune(before date: Date) { entries.removeAll { $0.end < date } }
}
