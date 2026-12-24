import Foundation

/// What an activity was judged to be.
struct ActivityChoice: Equatable, Codable, Sendable {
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

    /// Planned tasks first, then those in progress, then the latest changed. The model has a small context.
    static func pick(items: [TodoItem], plannedToday: [TodoItem], inProgress: [TodoItem], limit: Int = 20) -> [Self] {
        var seen = Set<String>()
        return Array((plannedToday + inProgress + items.sorted { $0.updatedAt > $1.updatedAt })
            .filter { $0.deletedAt == nil && !$0.isCompleted && seen.insert($0.title.prefix(100).lowercased()).inserted }
            .prefix(limit)
            .map { Self(id: $0.id, title: String($0.title.prefix(100))) })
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

    var isRight: Bool? { reviewed ? correction == nil : nil }
}

struct TrialLog: Equatable, Codable, Sendable {
    var entries: [TrialEntry] = []

    struct Score: Equatable { var right = 0; var total = 0 }

    /// How many reviewed decisions were right. Windows it could not read are not decisions.
    func score(sure: Bool) -> Score {
        entries.reduce(into: Score()) { score, entry in
            guard entry.sure == sure, entry.choice.kind != .unreadable, let right = entry.isRight else { return }
            score.total += 1
            if right { score.right += 1 }
        }
    }

    func entries(in period: DateInterval) -> [TrialEntry] {
        entries.filter { $0.end > period.start && $0.start < period.end }
    }

    /// Continues the last entry when the same window was judged the same way again.
    mutating func add(_ entry: TrialEntry, gap: TimeInterval) -> UUID {
        if let last = entries.last, !last.reviewed, last.bundleID == entry.bundleID, last.windowTitle == entry.windowTitle,
           last.choice == entry.choice, last.sure == entry.sure, entry.start.timeIntervalSince(last.end) <= gap {
            entries[entries.count - 1].end = max(last.end, entry.end)
            return last.id
        }
        entries.append(entry)
        return entry.id
    }

    mutating func review(_ id: UUID, correction: ActivityChoice?) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].reviewed = true
        entries[index].correction = correction
    }

    mutating func undoReview(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].reviewed = false
        entries[index].correction = nil
    }

    mutating func prune(before date: Date) { entries.removeAll { $0.end < date } }
}
