import AppKit
import Observation
import SwiftUI

/// Drives an in-window row drag: the floating preview, the preview gap, edge
/// auto-scroll, spring-loaded headers and cancellation. Geometry is measured live
/// from AppKit views so it stays correct while the list scrolls.
@MainActor @Observable
final class ReorderDragController {
    enum Phase: Equatable { case idle, dragging, settling, cancelling }

    struct Source: Equatable {
        let id: UUID
        let zone: DropZone
        let size: CGSize
        /// Pointer position inside the row when the drag began.
        let grab: CGPoint
    }

    private(set) var phase = Phase.idle
    private(set) var source: Source?
    /// The slot where the gap is shown. Nil when the drop would change nothing or is not allowed.
    private(set) var slot: DropSlot?
    /// The overlay's frame in window content coordinates (top-down).
    private(set) var overlayFrame = CGRect.zero
    private(set) var allowed = true
    private(set) var lifted = false
    var reduceMotion = false

    /// Maps a raw slot to where the item will actually land, or nil when that drop is not allowed.
    @ObservationIgnored var effectiveSlot: (Source, DropSlot) -> DropSlot? = { _, slot in slot }
    /// Commits the drop with the hovered (raw) slot. Called without animation once the overlay has landed.
    @ObservationIgnored var perform: (Source, DropSlot) -> Bool = { _, _ in false }
    /// Asked to expand a collapsed zone after hovering its header. Returns true when it expanded.
    @ObservationIgnored var springLoad: (DropZone) -> Bool = { _ in false }

    @ObservationIgnored private var elements: [ObjectIdentifier: Registration] = [:]
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private weak var scrollView: NSScrollView?
    @ObservationIgnored private var pointer = CGPoint.zero
    /// The hovered slot behind `slot`, which may differ once mapped to where the item really lands.
    @ObservationIgnored private var rawSlot: DropSlot?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var scroller: AutoScroller?
    @ObservationIgnored private var springTask: Task<Void, Never>?
    @ObservationIgnored private var springZone: DropZone?
    @ObservationIgnored private var finishTask: Task<Void, Never>?

    static let spring = Animation.spring(response: 0.3, dampingFraction: 0.82)
    private var animation: Animation? { reduceMotion ? nil : Self.spring }

    var isActive: Bool { phase != .idle }
    func isSource(_ id: UUID) -> Bool { source?.id == id }
    /// The moved row is hidden while the preview flies into its place.
    func isSettling(_ id: UUID) -> Bool { phase == .settling && source?.id == id }

    // MARK: Registration

    struct Registration {
        weak var view: NSView?
        var zone: DropZone
        var kind: DropElement.Kind
    }

    func register(_ view: NSView, zone: DropZone, kind: DropElement.Kind) {
        elements[ObjectIdentifier(view)] = Registration(view: view, zone: zone, kind: kind)
    }

    func unregister(_ view: NSView) {
        elements[ObjectIdentifier(view)] = nil
    }

    private func measuredElements() -> [DropElement] {
        guard let content = window?.contentView else { return [] }
        var result: [DropElement] = []
        for (key, entry) in elements {
            guard let view = entry.view else { elements[key] = nil; continue }
            guard view.window === window, !view.isHiddenOrHasHiddenAncestor else { continue }
            var rect = view.convert(view.bounds, to: content)
            // Rows scrolled out of sight are not targets: clip to the scroll view.
            if let clip = view.enclosingScrollView?.contentView {
                rect = rect.intersection(clip.convert(clip.bounds, to: content))
                if rect.isNull || rect.height < 1 { continue }
            }
            result.append(DropElement(zone: entry.zone, kind: entry.kind, rect: flipped(rect, in: content)))
        }
        return result
    }

    private func rowRect(_ id: UUID) -> CGRect? {
        measuredElements().first { $0.kind == .row(id) }?.rect
    }

    private func flipped(_ rect: CGRect, in content: NSView) -> CGRect {
        content.isFlipped ? rect : CGRect(x: rect.minX, y: content.bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    private func contentPoint(_ event: NSEvent) -> CGPoint? {
        guard let content = window?.contentView else { return nil }
        let point = content.convert(event.locationInWindow, from: nil)
        return content.isFlipped ? point : CGPoint(x: point.x, y: content.bounds.height - point.y)
    }

    // MARK: Lifecycle

    /// Starts dragging row `id` from `view`. Returns false when a drag is already running.
    @discardableResult func begin(id: UUID, zone: DropZone, from view: NSView, event: NSEvent) -> Bool {
        guard phase == .idle, let window = view.window else { return false }
        finishTask?.cancel()
        self.window = window
        scrollView = view.enclosingScrollView
        guard let point = contentPoint(event) else { return false }
        let origin = rowRect(id) ?? flipped(view.convert(view.bounds, to: window.contentView), in: window.contentView!)
        pointer = point
        source = Source(id: id, zone: zone, size: origin.size, grab: CGPoint(x: point.x - origin.minX, y: point.y - origin.minY))
        overlayFrame = origin
        phase = .dragging
        allowed = true
        slot = nil
        lifted = false
        withAnimation(animation) { lifted = true }
        install()
        NSCursor.closedHand.set()
        return true
    }

    private func install() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
            guard let self, self.phase == .dragging else { return event }
            switch event.type {
            case .leftMouseDragged: self.move(event); return nil
            case .leftMouseUp:
                // Resolve the release point itself; a fast drag can end before another drag event arrives.
                self.move(event)
                self.drop()
                return nil
            case .keyDown where event.keyCode == 53: self.cancel(); return nil
            case .keyDown: return nil
            default: return event
            }
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
        if let scrollView { scroller = AutoScroller(scrollView: scrollView) { [weak self] in self?.autoScrollTick($0) ?? false } }
    }

    private func uninstall() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        scroller?.stop()
        scroller = nil
        springTask?.cancel()
        springTask = nil
        springZone = nil
        NSCursor.arrow.set()
    }

    private func move(_ event: NSEvent) {
        guard let point = contentPoint(event) else { return }
        pointer = point
        updateOverlay()
        resolve()
        scroller?.start()
    }

    private func updateOverlay() {
        guard let source else { return }
        overlayFrame = CGRect(origin: CGPoint(x: pointer.x - source.grab.x, y: pointer.y - source.grab.y), size: source.size)
    }

    private func resolve() {
        guard let source, phase == .dragging else { return }
        // Outside the list nothing is targeted, so releasing there cancels.
        if let scrollView, let content = window?.contentView,
           !flipped(scrollView.convert(scrollView.bounds, to: content), in: content).contains(pointer) {
            rawSlot = nil
            setSlot(nil, allowed: true)
            hoverHeader(nil)
            return
        }
        switch SlotResolver.resolve(pointer: pointer, elements: measuredElements(), source: source.id) {
        case .keep:
            return
        case .origin:
            rawSlot = nil
            setSlot(nil, allowed: true)
            hoverHeader(nil)
        case .slot(let raw):
            hoverHeader(raw.zone)
            if let effective = effectiveSlot(source, raw) {
                let unchanged = effective == originSlot(of: source)
                rawSlot = unchanged ? nil : raw
                setSlot(unchanged ? nil : effective, allowed: true)
            } else {
                rawSlot = nil
                setSlot(nil, allowed: false)
            }
        }
    }

    /// The slot that would put the source exactly where it already is.
    private func originSlot(of source: Source) -> DropSlot? {
        let rows = measuredElements().filter { $0.zone == source.zone && $0.kind.rowID != nil }.sorted { $0.rect.minY < $1.rect.minY }
        guard let index = rows.firstIndex(where: { $0.kind == .row(source.id) }) else { return nil }
        return DropSlot(zone: source.zone, before: rows.indices.contains(index + 1) ? rows[index + 1].kind.rowID : nil)
    }

    private func setSlot(_ value: DropSlot?, allowed: Bool) {
        if self.allowed != allowed {
            self.allowed = allowed
            (allowed ? NSCursor.closedHand : NSCursor.operationNotAllowed).set()
        }
        guard slot != value else { return }
        withAnimation(animation) { slot = value }
    }

    private func hoverHeader(_ zone: DropZone?) {
        guard case .header = zone else {
            springTask?.cancel(); springTask = nil; springZone = nil
            return
        }
        guard springZone != zone else { return }
        springTask?.cancel()
        springZone = zone
        springTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, let zone, self.springZone == zone, self.phase == .dragging else { return }
            withAnimation(self.animation) { _ = self.springLoad(zone) }
        }
    }

    /// Returns false when nothing scrolled, so the scroller can stop.
    private func autoScrollTick(_ interval: CFTimeInterval) -> Bool {
        guard phase == .dragging, let scrollView, let content = window?.contentView else { return false }
        let visible = flipped(scrollView.convert(scrollView.bounds, to: content), in: content)
        let velocity = AutoScrollSpeed.velocity(pointer: pointer.y, visibleMinY: visible.minY, visibleMaxY: visible.maxY)
        guard velocity != 0, let document = scrollView.documentView else { return false }
        let clip = scrollView.contentView
        var bounds = clip.bounds
        let direction: CGFloat = document.isFlipped ? 1 : -1
        bounds.origin.y += velocity * direction * CGFloat(min(interval, 1.0 / 30))
        let constrained = clip.constrainBoundsRect(bounds)
        guard abs(constrained.origin.y - clip.bounds.origin.y) > 0.01 else { return false }
        clip.scroll(to: constrained.origin)
        scrollView.reflectScrolledClipView(clip)
        resolve()
        return true
    }

    /// Commits at once, then lands the preview on the moved row while that row stays hidden.
    func drop() {
        guard phase == .dragging, let source else { return }
        uninstall()
        guard slot != nil, let raw = rawSlot, allowed else { return cancel(force: true) }
        let gap = gapRect()
        phase = .settling
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        var committed = false
        withTransaction(transaction) {
            committed = perform(source, raw)
            slot = nil
            rawSlot = nil
        }
        guard committed else { return cancel(force: true) }
        // Measure after the list has laid out the moved row.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.phase == .settling else { return }
            let target = self.rowRect(source.id) ?? gap ?? self.overlayFrame
            self.land(at: target) { [weak self] in self?.reset() }
        }
    }

    /// Springs the preview back to the source row, then clears the drag.
    func cancel() { cancel(force: false) }

    private func cancel(force: Bool) {
        guard phase == .dragging || force, let source else { return }
        uninstall()
        phase = .cancelling
        withAnimation(animation) { slot = nil }
        let target = rowRect(source.id) ?? overlayFrame
        land(at: target) { [weak self] in self?.reset() }
    }

    private func land(at target: CGRect, completion: @escaping @MainActor () -> Void) {
        if reduceMotion {
            overlayFrame = target
            completion()
            return
        }
        withAnimation(Self.spring) {
            overlayFrame = target
            lifted = false
        }
        finishTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(240))
            guard !Task.isCancelled else { return }
            completion()
        }
    }

    private func gapRect() -> CGRect? {
        measuredElements().first { $0.kind == .gap }?.rect
    }

    /// Clears all state immediately, for example when the store changes underneath the drag.
    func reset() {
        uninstall()
        finishTask?.cancel()
        finishTask = nil
        phase = .idle
        source = nil
        slot = nil
        rawSlot = nil
        lifted = false
        allowed = true
    }
}

/// Calls `tick` on every display frame while the pointer sits in an auto-scroll band.
@MainActor
private final class AutoScroller: NSObject {
    private weak var scrollView: NSScrollView?
    private let tick: (CFTimeInterval) -> Bool
    private var link: CADisplayLink?
    private var last: CFTimeInterval?

    init(scrollView: NSScrollView, tick: @escaping (CFTimeInterval) -> Bool) {
        self.scrollView = scrollView
        self.tick = tick
    }

    func start() {
        guard link == nil, let scrollView else { return }
        let link = scrollView.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        last = nil
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        let interval = last.map { link.timestamp - $0 } ?? (1.0 / 60)
        last = link.timestamp
        if !tick(interval) { stop() }
    }
}
