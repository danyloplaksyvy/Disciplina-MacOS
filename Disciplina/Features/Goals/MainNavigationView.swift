import SwiftUI
import Observation

struct MainNavigationView: View {
    let store: TaskStore
    let presence: PresenceMonitor
    let route: MainRoute
    let openSettings: () -> Void
    private typealias Destination = MainRoute.Destination
    private var destination: Destination { route.destination }
    @State private var visibility: NavigationSplitViewVisibility = .all
    @State private var compact = false
    @State private var wideSidebarVisible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { geometry in
            NavigationSplitView(columnVisibility: $visibility) {
                List {
                    ForEach(Destination.allCases, id: \.self) { value in
                        Button { navigate(value) } label: {
                            Label(value.rawValue, systemImage: Self.symbol(value))
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5).contentShape(Rectangle())
                        }.buttonStyle(.plain).listRowBackground(destination == value ? Theme.accent.opacity(0.16) : Color.clear)
                            .accessibilityIdentifier("navigate-\(value.rawValue.lowercased())")
                            .accessibilityAddTraits(destination == value ? .isSelected : [])
                    }
                    Button(action: openSettings) { Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5).contentShape(Rectangle()) }.buttonStyle(.plain)
                }.navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 220)
                    .toolbar(removing: .sidebarToggle)
            } detail: {
                VStack(spacing: 0) {
                    DeletionNoticeView(store: store).padding(.horizontal, 24)
                    // Each destination keeps its SwiftUI state in a retained native host.
                    // Native hiding also removes embedded scroll views from hit testing.
                    ZStack {
                        RetainedDestination(isVisible: destination == .overview) { isVisible in
                            OverviewView(store: store, advice: presence.advice, trial: presence.trial, route: route, isVisible: isVisible).tint(Theme.accent)
                        }
                        RetainedDestination(isVisible: destination == .tasks) { _ in
                            MainTaskWindowView(store: store).tint(Theme.accent)
                        }
                        RetainedDestination(isVisible: destination == .activity) { isVisible in
                            ActivityView(store: store, presence: presence, route: route, isVisible: isVisible).tint(Theme.accent)
                        }
                        RetainedDestination(isVisible: destination == .goals) { _ in
                            GoalsView(store: store, route: route).tint(Theme.accent)
                        }
                    }
                }.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            }.navigationSplitViewStyle(.balanced)
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) {
                        if !compact {
                            Button(action: toggleSidebar) {
                                Label(visibility == .detailOnly ? "Open Sidebar" : "Hide Sidebar", systemImage: "sidebar.left")
                            }.accessibilityIdentifier("sidebar-toggle")
                        }
                        if visibility == .detailOnly {
                            Menu(destination.rawValue) {
                                ForEach(Destination.allCases, id: \.self) { value in
                                    Button(value.rawValue) { navigate(value) }
                                }
                                Divider()
                                Button("Settings", action: openSettings)
                            }.accessibilityIdentifier("compact-navigation")
                        }
                    }
                }
                .onChange(of: geometry.size.width < 1000, initial: true) { _, isCompact in
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        compact = isCompact
                        visibility = isCompact || !wideSidebarVisible ? .detailOnly : .all
                    }
                }
                #if DEBUG || SEARCH_PROFILING
                .onReceive(NotificationCenter.default.publisher(for: .benchmarkOpenGoal)) { _ in navigate(.goals) }
                #endif
                .onReceive(NotificationCenter.default.publisher(for: .focusTaskSearch)) { _ in
                    if destination != .tasks {
                        navigate(.tasks)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .focusNewTask)) { _ in
                    if destination != .tasks {
                        navigate(.tasks)
                        DispatchQueue.main.async { NotificationCenter.default.post(name: .focusNewTask, object: nil) }
                    }
                }
        }.frame(minWidth: 760, minHeight: 400).tint(Theme.accent)
    }
    private func toggleSidebar() {
        wideSidebarVisible = visibility == .detailOnly
        var transaction = Transaction(animation: reduceMotion ? nil : .default)
        transaction.disablesAnimations = reduceMotion
        withTransaction(transaction) { visibility = wideSidebarVisible ? .all : .detailOnly }
    }

    private func navigate(_ value: Destination) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        route.destination = value
    }
    private static func symbol(_ value: Destination) -> String {
        switch value {
        case .overview: "gauge.with.needle"
        case .tasks: "checklist"
        case .goals: "target"
        case .activity: "calendar"
        }
    }
}

/// Opacity alone leaves AppKit-backed descendants participating in native events.
/// Keep the host and its state alive, but hide the entire native subtree.
private struct RetainedDestination<Content: View>: NSViewRepresentable {
    let isVisible: Bool
    @ViewBuilder var content: (Bool) -> Content

    @MainActor @Observable final class Visibility {
        var isVisible: Bool
        init(_ isVisible: Bool) { self.isVisible = isVisible }
    }

    struct Root: View {
        let visibility: Visibility
        let content: (Bool) -> Content
        var body: some View { content(visibility.isVisible) }
    }

    func makeNSView(context: Context) -> NSHostingView<Root> {
        let view = NSHostingView(rootView: Root(visibility: Visibility(isVisible), content: content))
        view.sizingOptions = []
        view.isHidden = !isVisible
        return view
    }

    func updateNSView(_ view: NSHostingView<Root>, context: Context) {
        guard view.rootView.visibility.isVisible != isVisible else { return }
        view.isHidden = !isVisible
        view.rootView.visibility.isVisible = isVisible
    }
}
