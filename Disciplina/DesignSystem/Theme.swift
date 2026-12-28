import AppKit
import SwiftUI

enum Theme {
    static let primary = NSColor(srgbRed: 122/255, green: 40/255, blue: 73/255, alpha: 1)
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 231/255, green: 169/255, blue: 190/255, alpha: 1) : primary
    })
}

/// A progress bar in the accent colour. The system's bar turns blue when macOS switches between light and dark.
struct AccentProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View { Bar(fraction: configuration.fractionCompleted ?? 0) }

    private struct Bar: View {
        let fraction: Double
        @Environment(\.controlActiveState) private var activeState
        var body: some View {
            GeometryReader { geometry in
                Capsule().fill(.quaternary)
                Capsule().fill(activeState == .inactive ? Color.secondary : Theme.accent)
                    .frame(width: fraction > 0 ? max(geometry.size.height, geometry.size.width * min(fraction, 1)) : 0)
            }.frame(height: 8).padding(.vertical, 6)
        }
    }
}

extension TaskStatus {
    var title: String { switch self { case .todo: "To Do"; case .inProgress: "In Progress"; case .completed: "Completed" } }
}

extension SessionEndReason {
    var title: String {
        switch self {
        case .paused: "Paused"
        case .switchedTask: "Switched task"
        case .completed: "Completed"
        case .movedToTodo: "Moved to To Do"
        case .deleted: "Deleted"
        case .systemSleep: "System sleep"
        case .appQuit: "App quit"
        case .manuallyAdded: "Manually added"
        case .detected: "Detected"
        case .interrupted: "Interrupted"
        case .goalChanged: "Goal changed"
        case .idle: "Paused when idle"
        }
    }
}
