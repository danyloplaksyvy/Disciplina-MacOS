import AppIntents

/// Phrases for Siri and Spotlight. Every intent is also available as an action in Shortcuts.
struct DisciplinaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddTaskIntent(), phrases: [
            "Add a task in \(.applicationName)",
            "Add a task to \(.applicationName)",
        ], shortTitle: "Add Task", systemImageName: "plus.circle")
        AppShortcut(intent: CreateGoalIntent(), phrases: [
            "Create a goal in \(.applicationName)",
            "New \(.applicationName) goal",
        ], shortTitle: "Create Goal", systemImageName: "flag")
        AppShortcut(intent: GetTodayTasksIntent(), phrases: [
            "What's on today in \(.applicationName)",
            "Show today's tasks in \(.applicationName)",
        ], shortTitle: "Today's Tasks", systemImageName: "checklist")
        AppShortcut(intent: StartTaskTimerIntent(), phrases: [
            "Start a timer in \(.applicationName)",
            "Start tracking time in \(.applicationName)",
        ], shortTitle: "Start Timer", systemImageName: "play.circle")
        AppShortcut(intent: PauseTimerIntent(), phrases: [
            "Pause \(.applicationName)",
            "Pause the timer in \(.applicationName)",
        ], shortTitle: "Pause Timer", systemImageName: "pause.circle")
    }
}
