import AppKit
import SwiftUI

/// Registers the view it backs as a drop element while it is in a window.
struct DropTarget: NSViewRepresentable {
    let controller: ReorderDragController
    let zone: DropZone
    let kind: DropElement.Kind

    func makeNSView(context: Context) -> TargetView { TargetView() }
    func updateNSView(_ view: TargetView, context: Context) {
        view.configure(controller: controller, zone: zone, kind: kind)
    }
    static func dismantleNSView(_ view: TargetView, coordinator: ()) { view.detach() }

    final class TargetView: NSView {
        private weak var controller: ReorderDragController?
        private var zone: DropZone?
        private var kind: DropElement.Kind?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(controller: ReorderDragController, zone: DropZone, kind: DropElement.Kind) {
            if self.controller !== controller { self.controller?.unregister(self) }
            self.controller = controller; self.zone = zone; self.kind = kind
            registerIfPossible()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { controller?.unregister(self) } else { registerIfPossible() }
        }

        func detach() { controller?.unregister(self) }

        private func registerIfPossible() {
            guard window != nil, let controller, let zone, let kind else { return }
            controller.register(self, zone: zone, kind: kind)
        }
    }
}

/// Covers a row's tappable body. A click opens details; moving 5 pt starts a drag.
struct DragSource: NSViewRepresentable {
    let id: UUID
    let zone: DropZone
    let controller: ReorderDragController
    var enabled = true
    var click: () -> Void = {}

    func makeNSView(context: Context) -> SourceView { SourceView() }
    func updateNSView(_ view: SourceView, context: Context) {
        view.id = id; view.zone = zone; view.controller = controller; view.enabled = enabled; view.click = click
    }

    final class SourceView: NSView {
        var id: UUID?
        var zone: DropZone?
        weak var controller: ReorderDragController?
        var enabled = true
        var click: (() -> Void)?
        private var pressPoint: NSPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Context menus belong to the row underneath.
            guard NSApp.currentEvent?.type != .rightMouseDown else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard !event.modifierFlags.contains(.control) else { super.mouseDown(with: event); return }
            pressPoint = event.locationInWindow
        }

        override func mouseUp(with event: NSEvent) {
            guard pressPoint != nil else { return }
            pressPoint = nil
            guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            if let outline = enclosingScrollView?.documentView as? NSOutlineView {
                window?.makeFirstResponder(outline)
            }
            click?()
        }

        override func mouseDragged(with event: NSEvent) {
            guard enabled, let pressPoint, let id, let zone, let controller else { return }
            let point = event.locationInWindow
            guard hypot(point.x - pressPoint.x, point.y - pressPoint.y) >= 5 else { return }
            self.pressPoint = nil
            // Like a click, a drag moves focus to the list so Command-Z undoes the drop, not a text edit.
            if let outline = enclosingScrollView?.documentView as? NSOutlineView { window?.makeFirstResponder(outline) }
            else if window?.firstResponder is NSText { window?.makeFirstResponder(nil) }
            controller.begin(id: id, zone: zone, from: self, event: event)
        }
    }
}

extension View {
    /// Marks this view as row `id` in `zone`, and dims it while it is being dragged.
    func dropRow(_ id: UUID, zone: DropZone, controller: ReorderDragController) -> some View {
        modifier(DropRowModifier(id: id, zone: zone, controller: controller))
    }

    /// Marks this view as a zone filler: headers and empty states.
    func dropAnchor(_ zone: DropZone, before: UUID? = nil, controller: ReorderDragController) -> some View {
        background(DropTarget(controller: controller, zone: zone, kind: .anchor(before: before)).accessibilityHidden(true))
    }

    /// Draws the floating preview of the dragged row above this view.
    func dragOverlay<Preview: View>(_ controller: ReorderDragController, @ViewBuilder preview: @escaping (UUID) -> Preview) -> some View {
        overlay { DragOverlay(controller: controller, preview: preview) }
    }
}

private struct DropRowModifier: ViewModifier {
    let id: UUID
    let zone: DropZone
    let controller: ReorderDragController

    func body(content: Content) -> some View {
        let settling = controller.isSettling(id)
        let ghost = controller.isSource(id) && !settling
        content
            .background(DropTarget(controller: controller, zone: zone, kind: .row(id)).accessibilityHidden(true))
            .opacity(settling ? 0 : ghost ? 0.35 : 1)
            .overlay {
                if ghost {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Theme.accent.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .allowsHitTesting(false)
                }
            }
    }
}

/// The space that opens where the dragged row would land.
struct DropGap: View {
    let controller: ReorderDragController
    let zone: DropZone

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Theme.accent.opacity(0.10))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1))
            .frame(height: controller.source?.size.height ?? 0)
            .frame(maxWidth: .infinity)
            .background(DropTarget(controller: controller, zone: zone, kind: .gap))
            .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            .accessibilityHidden(true)
    }
}

/// Inserts a `DropGap` into a zone's rows when the open slot belongs to it.
/// The rows of a drop zone in a stack, with the drop gap where a drag would land.
/// Inside a `List`, use `dropZoneListRows` instead.
@MainActor @ViewBuilder func dropZoneRows<Item: Identifiable, Row: View>(
    _ items: [Item], zone: DropZone, controller: ReorderDragController, @ViewBuilder row: @escaping (Item) -> Row
) -> some View where Item.ID == UUID {
    ForEach(dropZoneEntries(items, zone: zone, controller: controller)) { entry in
        switch entry {
        case .gap: DropGap(controller: controller, zone: zone)
        case .item(let item): row(item)
        }
    }
}

/// The rows of a drop zone inside a `List`, each tagged with its item's id for selection and
/// given its row background (row traits only count on a row's outermost view).
///
/// Every element is exactly one view (the gap or the row, inside one container), so the
/// `List` can count rows without building them. Content that might be a gap or a row,
/// or a custom view wrapping the `ForEach`, makes it build every row on each update: with
/// 10,000 tasks a search keystroke took over half a second instead of tens of milliseconds.
@MainActor func dropZoneListRows<Item: Identifiable, Row: View, Background: View>(
    _ items: [Item], zone: DropZone, controller: ReorderDragController,
    background: @escaping (Item) -> Background, @ViewBuilder row: @escaping (Item) -> Row
) -> some View where Item.ID == UUID {
    ForEach(dropZoneEntries(items, zone: zone, controller: controller)) { entry in
        ZStack(alignment: .leading) {
            switch entry {
            case .gap: DropGap(controller: controller, zone: zone)
            case .item(let item): row(item)
            }
        }
        .listRowBackground(entry.item.map(background))
        .tag(entry.item?.id)
    }
}

@MainActor private func dropZoneEntries<Item: Identifiable>(
    _ items: [Item], zone: DropZone, controller: ReorderDragController
) -> [DropZoneEntry<Item>] where Item.ID == UUID {
    var entries = items.map(DropZoneEntry.item)
    if let slot = controller.slot, slot.zone == zone {
        let index = slot.before.flatMap { before in items.firstIndex { $0.id == before } } ?? entries.count
        entries.insert(.gap("drop-gap-\(zone)"), at: index)
    }
    return entries
}

/// One element of a drop zone: always exactly one view, so a `List` can count rows cheaply.
enum DropZoneEntry<Item: Identifiable>: Identifiable where Item.ID == UUID {
    case gap(String), item(Item)
    var item: Item? { if case .item(let item) = self { item } else { nil } }
    var id: AnyHashable {
        switch self {
        case .gap(let id): id
        case .item(let item): item.id
        }
    }
}

private struct DragOverlay<Preview: View>: View {
    let controller: ReorderDragController
    let preview: (UUID) -> Preview

    var body: some View {
        GeometryReader { proxy in
            if let source = controller.source {
                // Overlay coordinates are relative to this view; the controller measures in window content coordinates.
                let origin = proxy.frame(in: .global).origin
                let frame = controller.overlayFrame
                preview(source.id)
                    .frame(width: frame.width, height: frame.height)
                    .background(.background, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08)))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .scaleEffect(controller.lifted ? 1.03 : 1)
                    .shadow(color: .black.opacity(controller.lifted ? 0.22 : 0), radius: controller.lifted ? 14 : 0, y: controller.lifted ? 6 : 0)
                    .opacity(controller.allowed ? 1 : 0.6)
                    .position(x: frame.midX - origin.x, y: frame.midY - origin.y)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .allowsHitTesting(false)
    }
}
