import AppKit
import SwiftUI
import Testing
@testable import Disciplina

/// At midnight the task list once mixed the new day with the previous day's groups. SwiftUI's diff
/// then crashed, or threw inside AppKit and left a window that ignored every click.
@Suite @MainActor struct DayChangeListTests {
    @Test func listSurvivesDayChangesOnScreen() async throws {
        let calendar = LocalDay.calendar(), now = Date()
        let repository = MemoryRepository()
        var snapshot = TaskSnapshot()
        // Past days hold only completed planned tasks; today has one left.
        for (offset, count) in [2, 6, 3, 1, 0, 4, 5, 2].enumerated() {
            let created = try #require(calendar.date(byAdding: .day, value: -offset, to: now))
            for index in 0..<count {
                let done = offset > 0 || index > 0
                let task = TodoItem(id: UUID(), title: "Day \(offset) task \(index)", createdAt: created, updatedAt: created,
                                    completedAt: done ? created : nil, status: done ? .completed : .todo)
                snapshot.tasks.append(task)
                snapshot.appendToPlan(id: task.id, day: LocalDay(created))
            }
        }
        try repository.commit(snapshot)
        let store = TaskStore(service: TaskService(repository: repository))
        store.calendarChanged(now: now)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: MainTaskWindowView(store: store))
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(500))
        #expect(rowCount(in: window) > 8)

        for day in 1...4 {
            store.calendarChanged(now: now.addingTimeInterval(86_400 * Double(day)))
            try await Task.sleep(for: .milliseconds(150))
            // Creating a task moves the list back to the real day and changes its rows in one step.
            #expect(store.create(title: "New \(day)"))
            try await Task.sleep(for: .milliseconds(150))
        }
        // The list still follows the store: a new task adds exactly one row.
        let before = rowCount(in: window)
        #expect(store.create(title: "Last"))
        try await Task.sleep(for: .milliseconds(500))
        #expect(rowCount(in: window) == before + 1)
    }

    private func rowCount(in window: NSWindow) -> Int {
        func outline(_ view: NSView) -> NSOutlineView? {
            (view as? NSOutlineView) ?? view.subviews.lazy.compactMap { outline($0) }.first
        }
        return window.contentView.flatMap(outline)?.numberOfRows ?? 0
    }
}
