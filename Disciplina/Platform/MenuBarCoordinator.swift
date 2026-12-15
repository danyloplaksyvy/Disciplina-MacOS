import AppKit
import SwiftUI
import Observation

@MainActor @Observable
final class PopoverMetrics {
    var maximumHeight: CGFloat = 600
    var focusToken = 0
    var editingTaskID: UUID?
}

@MainActor
final class MenuBarCoordinator: NSObject, NSWindowDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var panel: StatusPanel?
    private var makeContent: (() -> NSView)?
    private var anchor: NSRect?
    private var display: NSScreen?
    private var localMouse: Any?
    private var outsideMouse: Any?
    private let metrics = PopoverMetrics()
    private var store: TaskStore?
    private var presence: PresenceMonitor?
    private var symbol = "checkmark.circle"
    private var appearanceObserver: NSKeyValueObservation?
    private var isDark: Bool?
    init(dependencies: AppDependencies, openMain: @escaping () -> Void, openSettings: @escaping () -> Void) {
        self.store = dependencies.store
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        setContent(dependencies: dependencies, openMain: openMain, openSettings: openSettings)
        item.button?.target = self; item.button?.action = #selector(toggle)
        item.button?.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: nil)
        item.button?.imagePosition = .imageRight
        // Setting the title re-announces the appearance even when it is unchanged; react to real
        // light/dark switches only, or each update would schedule another forever.
        appearanceObserver = item.button?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.appearanceChanged() }
        }
    }
    func setContent(dependencies: AppDependencies, openMain: @escaping () -> Void, openSettings: @escaping () -> Void) {
        close()
        panel?.contentView = nil
        store = dependencies.store
        presence = dependencies.presence
        if let store {
            host(MenuBarTaskView(store: store, presence: dependencies.presence, metrics: metrics,
                openMain: { [weak self] in self?.close(); openMain() }, openSettings: { [weak self] in self?.close(); openSettings() }, close: { [weak self] in self?.close() }))
        } else {
            host(StartupFailureView(dependencies: dependencies).frame(width: 380))
        }
        observe()
    }
    private func observe() {
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }
    private func appearanceChanged() {
        guard let button = item.button else { return }
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard isDark != dark else { return }
        isDark = dark
        update()
    }
    private func update() {
        guard let button = item.button else { return }
        guard let store else {
            button.title = "—"
            button.setAccessibilityLabel("Disciplina: Task count unavailable")
            button.toolTip = "Disciplina: Task count unavailable"
            return
        }
        let running = !store.unavailable ? store.timer.running : nil
        let nudging = running == nil && !store.unavailable && presence?.nudge != nil
        let wanted = nudging ? "clock.badge.exclamationmark" : "checkmark.circle"
        if symbol != wanted {
            symbol = wanted
            button.image = NSImage(systemSymbolName: wanted, accessibilityDescription: nil)
        }
        let title = running == nil ? store.menuBarStatus.text : DurationText.precise(store.timer.elapsedMilliseconds)
        let value = NSMutableAttributedString(string: running == nil ? title : "● \(title)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular),
            .foregroundColor: NSColor.labelColor
        ])
        if running != nil {
            let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            value.addAttribute(.foregroundColor, value: dark ? NSColor(srgbRed: 231/255, green: 169/255, blue: 190/255, alpha: 1) : Theme.primary,
                               range: NSRange(location: 0, length: 1))
        }
        if !button.attributedTitle.isEqual(to: value) { button.attributedTitle = value }
        let name = running.flatMap { session in store.items.first { $0.id == session.taskID }?.title }
        let label = name.map { "Disciplina: Timing \($0)" } ?? (nudging ? "Disciplina: No timer running" : store.menuBarStatus.accessibilityLabel)
        if button.accessibilityLabel() != label { button.setAccessibilityLabel(label) }
        let toolTip = name.map { "Timing \($0): \(title)" } ?? label
        if button.toolTip != toolTip { button.toolTip = toolTip }
    }
    private func host<Content: View>(_ content: Content) {
        makeContent = { [weak self] in
            let view = StatusContent(rootView: content.background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 10)))
            view.sizingOptions = [.intrinsicContentSize]
            view.sizeChanged = { [weak self] in self?.positionPanel() }
            return view
        }
    }

    private func presentationPanel() -> StatusPanel {
        if let panel { return panel }
        let panel = StatusPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.identifier = .init("status-panel")
        panel.title = "Disciplina menu"
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications]
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.delegate = self
        panel.contentView = nil
        panel.dismiss = { [weak self] in
            guard let self else { return }
            if metrics.editingTaskID != nil { metrics.editingTaskID = nil }
            else { close() }
        }
        self.panel = panel
        return panel
    }

    private var buttonRect: NSRect? {
        guard let button = item.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// Shows the popover if it is not already open.
    func open() {
        guard panel?.isVisible != true else { return }
        toggle()
    }

    @objc private func toggle() {
        if panel?.isVisible == true { close(); return }
        guard let rect = buttonRect,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) }) else { return }
        let panel = presentationPanel()
        if panel.contentView == nil { panel.contentView = makeContent?() }
        display = screen
        anchor = rect
        let available = screen.visibleFrame
        metrics.maximumHeight = min(600, max(32, min(rect.minY - 2, available.maxY) - available.minY))
        positionPanel()
        panel.makeKeyAndOrderFront(nil)
        item.button?.highlight(true)
        observeOutsideClicks()
    }

    private func positionPanel() {
        guard let panel, let anchor, let display, let content = panel.contentView else { return }
        let available = display.visibleFrame
        let width = min(380, available.width)
        let top = min(anchor.minY - 2, available.maxY)
        let height = min(max(1, ceil(content.fittingSize.height)), metrics.maximumHeight, max(1, top - available.minY))
        let x = min(max(available.minX, anchor.midX - width / 2), available.maxX - width)
        let frame = NSRect(x: x.rounded(), y: top - height, width: width, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func windowDidBecomeKey(_ notification: Notification) { metrics.focusToken += 1 }

    private func observeOutsideClicks() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMouse = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if let self, event.window !== self.panel, event.window?.parent !== self.panel,
               self.buttonRect?.contains(NSEvent.mouseLocation) != true { self.close() }
            return event
        }
        outsideMouse = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            guard let self, self.buttonRect?.contains(NSEvent.mouseLocation) != true else { return }
            self.close()
        }
    }

    @objc private func spaceChanged() { close() }
    func close() {
        metrics.editingTaskID = nil
        if let localMouse { NSEvent.removeMonitor(localMouse) }
        if let outsideMouse { NSEvent.removeMonitor(outsideMouse) }
        localMouse = nil
        outsideMouse = nil
        anchor = nil
        display = nil
        panel?.orderOut(nil)
        item.button?.highlight(false)
    }
    func invalidate() {
        close()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NSStatusBar.system.removeStatusItem(item)
    }
}

private final class StatusPanel: NSPanel {
    var dismiss: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { dismiss?() }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// SwiftUI changes its intrinsic height when a task or Undo row appears.
private final class StatusContent<Content: View>: NSHostingView<Content> {
    var sizeChanged: (() -> Void)?
    private var pendingResize = false
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        guard !pendingResize, sizeChanged != nil else { return }
        pendingResize = true
        DispatchQueue.main.async { [weak self] in
            self?.pendingResize = false
            self?.sizeChanged?()
        }
    }
}
