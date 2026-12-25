import Observation
import Foundation

/// Which page the main window shows. The pages live in separate native hosts, so they share this object instead of bindings.
@MainActor @Observable
final class MainRoute {
    enum Destination: String, CaseIterable { case overview = "Overview", tasks = "Tasks", goals = "Goals", activity = "Activity" }
    var destination: Destination
    /// The goal, and the task inside it, shown in Goals.
    var goalID: UUID?
    var goalTaskID: UUID?
    /// Weekly Review instead of the calendar in Activity.
    var weekly = false
    /// Rises when another page asks for today's or this week's review, so Activity leaves whatever it was showing.
    private(set) var reviewRequests = 0

    init(_ destination: Destination = .overview) { self.destination = destination }

    func openGoal(_ id: UUID) {
        goalID = id
        goalTaskID = nil
        destination = .goals
    }
    /// Today in Activity, where the day's guesses are confirmed.
    func openDailyReview() {
        weekly = false
        reviewRequests += 1
        destination = .activity
    }
    func openWeeklyReview() {
        weekly = true
        reviewRequests += 1
        destination = .activity
    }
    /// After another database is opened, its goals are different ones.
    func forgetSelection() {
        goalID = nil
        goalTaskID = nil
    }
}
