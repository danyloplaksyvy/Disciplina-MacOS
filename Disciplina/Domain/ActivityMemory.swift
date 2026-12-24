import Foundation

/// What a window was used for, in a form that outlives one day's task: "Chess" tomorrow is a new task with the same title.
struct ActivitySubject: Equatable, Codable, Sendable {
    /// `.newTask` means useful work that fits no task, whatever title was suggested for it.
    var kind: ActivityChoice.Kind
    var title: String?
    var taskID: UUID?
    var seriesID: UUID?

    init?(_ choice: ActivityChoice, items: [TodoItem]) {
        guard choice.kind != .unreadable else { return nil }
        kind = choice.kind
        guard choice.kind == .task else { return }
        let task = items.first { $0.id == choice.taskID }
        title = task?.title ?? choice.title; taskID = choice.taskID; seriesID = task?.seriesID
    }

    init(_ task: TodoItem) { kind = .task; title = task.title; taskID = task.id; seriesID = task.seriesID }

    static func titleKey(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    func isSame(as other: Self) -> Bool {
        guard kind == other.kind else { return false }
        guard kind == .task else { return true }
        if taskID != nil && taskID == other.taskID || seriesID != nil && seriesID == other.seriesID { return true }
        guard let title, let theirs = other.title else { return false }
        return Self.sameTitle(title, theirs)
    }

    /// Compares by `titleKey`, but tells most different titles apart by their first plain letters. A guess is compared
    /// with every task, and folding thousands of titles is slow.
    static func sameTitle(_ one: String, _ other: String) -> Bool {
        for (a, b) in zip(one.utf8, other.utf8) where a != b {
            guard a > 32, b > 32, a < 127, b < 127 else { break }
            func lower(_ c: UInt8) -> UInt8 { (65...90).contains(c) ? c + 32 : c }
            if lower(a) != lower(b) { return false }
        }
        return titleKey(one) == titleKey(other)
    }

    /// The task this means on a day: that day's own one first, then an open one, then the latest. Nil when all are deleted.
    func task(on day: LocalDay, items: [TodoItem], calendar: Calendar) -> TodoItem? {
        guard kind == .task else { return nil }
        func rank(_ item: TodoItem) -> Int {
            if item.plannedDay == day || item.scheduledDay == day { return 4 }
            if item.completedAt.map({ LocalDay($0, calendar: calendar) == day }) == true { return 3 }
            if item.plannedDay == nil && LocalDay(item.createdAt, calendar: calendar) == day { return 3 }
            return item.isCompleted ? 1 : 2
        }
        return items.filter { $0.deletedAt == nil && isSame(as: Self($0)) }
            .max { (rank($0), $0.updatedAt, $0.id.uuidString) < (rank($1), $1.updatedAt, $1.id.uuidString) }
    }
}

/// Remembers what windows were used for, from the person's answers and from their timers.
struct ActivityMemory: Equatable, Codable, Sendable {
    static let retention: TimeInterval = 90 * 86_400
    static let capacity = 500
    /// A window answered for differently among its latest answers is used for several things.
    static let considered = 5
    static let hintSeconds: TimeInterval = 30 * 60, hintSessions = 2, hintShare = 0.9

    /// One per window, day and answer, so confirming a long day does not count many times.
    struct Answer: Equatable, Codable, Sendable {
        let day: LocalDay
        var subject: ActivitySubject
        /// The reviews behind it, so that undoing one takes it back.
        var reviews: [UUID]
    }
    struct TimerUse: Equatable, Codable, Sendable {
        var subject: ActivitySubject
        var seconds: TimeInterval
        var sessions: Int
        var lastSession: UUID
    }
    struct Window: Equatable, Codable, Sendable, Identifiable {
        let id: String
        let bundleID: String
        var title: String
        var answers: [Answer] = []
        var timers: [TimerUse] = []
        var lastSeen: Date
    }
    struct Recall: Equatable, Sendable { var subject: ActivitySubject; var sure: Bool }

    private(set) var windows: [String: Window] = [:]

    /// Counters and spinners in titles change all the time; the letters tell windows apart. Nil without any.
    static func key(bundleID: String, title: String) -> String? {
        let letters = title.filter(\.isLetter)
        return letters.isEmpty ? nil : bundleID + "|" + letters
    }

    /// Titles that say nothing about the content: the app's own name, or an empty page.
    static func isGeneric(_ title: String, appName: String) -> Bool {
        let letters = title.filter(\.isLetter).lowercased()
        return letters == appName.filter(\.isLetter).lowercased() || ["newtab", "untitled", "home", "startpage", "newchat"].contains(letters)
    }

    // MARK: Learning

    mutating func learn(bundleID: String, title: String, subject: ActivitySubject, day: LocalDay, review: UUID, now: Date) {
        change(bundleID: bundleID, title: title, now: now) { window in
            if let index = window.answers.firstIndex(where: { $0.day == day && $0.subject.isSame(as: subject) }) {
                if !window.answers[index].reviews.contains(review) { window.answers[index].reviews.append(review) }
                window.answers[index].subject = subject
            } else {
                window.answers.append(Answer(day: day, subject: subject, reviews: [review]))
                window.answers = Array(window.answers.suffix(20))
            }
        }
    }

    mutating func unlearn(review: UUID) {
        for (key, var window) in windows where window.answers.contains(where: { $0.reviews.contains(review) }) {
            for index in window.answers.indices { window.answers[index].reviews.removeAll { $0 == review } }
            window.answers.removeAll(where: \.reviews.isEmpty)
            windows[key] = window.answers.isEmpty && window.timers.isEmpty ? nil : window
        }
    }

    /// Time the window was in front while a timer ran.
    mutating func noteTimer(bundleID: String, title: String, subject: ActivitySubject, session: UUID, seconds: TimeInterval, now: Date) {
        guard seconds > 0 else { return }
        change(bundleID: bundleID, title: title, now: now) { window in
            if let index = window.timers.firstIndex(where: { $0.subject.isSame(as: subject) }) {
                window.timers[index].seconds += seconds
                window.timers[index].subject = subject
                if window.timers[index].lastSession != session { window.timers[index].sessions += 1; window.timers[index].lastSession = session }
            } else { window.timers.append(TimerUse(subject: subject, seconds: seconds, sessions: 1, lastSession: session)) }
        }
    }

    private mutating func change(bundleID: String, title: String, now: Date, _ body: (inout Window) -> Void) {
        guard let key = Self.key(bundleID: bundleID, title: title) else { return }
        var window = windows[key] ?? Window(id: key, bundleID: bundleID, title: title, lastSeen: now)
        window.title = String(title.prefix(200)); window.lastSeen = max(window.lastSeen, now)
        body(&window)
        windows[key] = window
        if windows.count > Self.capacity, let oldest = windows.values.min(by: { $0.lastSeen < $1.lastSeen }) { windows[oldest.id] = nil }
    }

    mutating func seen(_ key: String, now: Date) { if let last = windows[key]?.lastSeen, last < now { windows[key]!.lastSeen = now } }
    mutating func forget(_ id: String) { windows[id] = nil }
    mutating func prune(now: Date) { windows = windows.filter { $0.value.lastSeen >= now.addingTimeInterval(-Self.retention) } }

    // MARK: Recalling

    static func isMixed(_ window: Window) -> Bool {
        let latest = window.answers.suffix(considered)
        guard let first = latest.first else { return false }
        return !latest.allSatisfy { $0.subject.isSame(as: first.subject) }
    }
    func isMixed(_ key: String) -> Bool { windows[key].map(Self.isMixed) ?? false }

    /// What the timers point to, when they agree well enough.
    static func hint(_ window: Window) -> ActivitySubject? {
        guard let top = window.timers.max(by: { $0.seconds < $1.seconds }), top.seconds >= hintSeconds, top.sessions >= hintSessions,
              top.seconds >= hintShare * window.timers.reduce(0, { $0 + $1.seconds }) else { return nil }
        return top.subject
    }

    /// Nil when nothing is known or the window is used for several things, so the screen has to decide.
    static func recall(_ window: Window) -> Recall? {
        let hint = hint(window), latest = window.answers.suffix(considered)
        guard let last = latest.last else { return hint.map { Recall(subject: $0, sure: false) } }
        guard !isMixed(window) else { return nil }
        // Timers that clearly say something else outweigh being sure, but not the person's own answer.
        if let hint { return Recall(subject: last.subject, sure: hint.isSame(as: last.subject)) }
        return Recall(subject: last.subject, sure: latest.count >= 2)
    }

    func recall(bundleID: String, title: String, appName: String) -> Recall? {
        guard let key = Self.key(bundleID: bundleID, title: title), let window = windows[key], var found = Self.recall(window) else { return nil }
        if Self.isGeneric(title, appName: appName) { found.sure = false }
        return found
    }
}
