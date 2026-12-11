import CoreGraphics
import Foundation

/// A list region that can receive a dragged row.
enum DropZone: Hashable, Sendable {
    /// Today or a date's planned list. `completed` selects its completed part.
    case plan(LocalDay, completed: Bool)
    /// An unplanned status group under a creation date.
    case created(LocalDay, TaskStatus)
    /// A date header. Dropping plans the task for that day at the end.
    case header(LocalDay)
    case goalTasks(UUID, TaskStatus)
    case popover
    case milestones(UUID)
}

/// Where a dragged row would land: before `before`, or at the end of `zone` when nil.
struct DropSlot: Hashable, Sendable {
    var zone: DropZone
    var before: UUID?
}

/// A measured drop element, in top-down window content coordinates.
struct DropElement: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// A row representing item `id`.
        case row(UUID)
        /// A zone filler (header, empty state). Dropping lands at `before`, or at the end of the zone.
        case anchor(before: UUID?)
        /// The preview gap currently open at the resolved slot.
        case gap
    }
    var zone: DropZone
    var kind: Kind
    var rect: CGRect
}

/// Maps a pointer position to a raw slot. Pure so it can be tested without views.
enum SlotResolver {
    /// How far outside a row the pointer may be and still snap to it, so separators are not dead space.
    static let snapDistance: CGFloat = 14

    enum Result: Equatable {
        /// Keep whatever slot is open. The pointer is over the gap or in empty space.
        case keep
        /// The pointer is over the dragged row's own position.
        case origin
        case slot(DropSlot)
    }

    static func resolve(pointer: CGPoint, elements: [DropElement], source: UUID) -> Result {
        // Hit-test against the layout without the gap: everything below an open gap is
        // shifted back up by its height. Opening the gap therefore never moves the target
        // out from under the pointer, which is what made the old drag flicker.
        let gap = elements.first { $0.kind == .gap }?.rect
        let candidates = elements.filter { $0.kind != .gap }.map { element -> DropElement in
            guard let gap, element.rect.minY >= gap.minY - 0.5 else { return element }
            var shifted = element
            shifted.rect.origin.y -= gap.height
            return shifted
        }
        guard let hit = candidates.first(where: { $0.rect.contains(pointer) })
                ?? nearest(to: pointer, in: candidates) else { return .keep }
        switch hit.kind {
        case .gap:
            return .keep
        case .anchor(let before):
            return .slot(DropSlot(zone: hit.zone, before: before))
        case .row(let id):
            let rows = candidates.filter { $0.zone == hit.zone && $0.kind.rowID != nil }.sorted { $0.rect.minY < $1.rect.minY }
            let before: UUID?
            if pointer.y < hit.rect.midY {
                before = id
            } else {
                let index = rows.firstIndex { $0.kind.rowID == id }
                before = index.flatMap { rows.indices.contains($0 + 1) ? rows[$0 + 1].kind.rowID : nil }
            }
            if id == source || before == source { return .origin }
            // Landing directly after the source's row is the same position as the source.
            if let index = rows.firstIndex(where: { $0.kind.rowID == source }) {
                let next = rows.indices.contains(index + 1) ? rows[index + 1].kind.rowID : nil
                if before == next { return .origin }
            }
            return .slot(DropSlot(zone: hit.zone, before: before))
        }
    }

    private static func nearest(to pointer: CGPoint, in elements: [DropElement]) -> DropElement? {
        elements
            .filter { pointer.x >= $0.rect.minX - snapDistance && pointer.x <= $0.rect.maxX + snapDistance }
            .map { ($0, max($0.rect.minY - pointer.y, pointer.y - $0.rect.maxY, 0)) }
            .filter { $0.1 <= snapDistance }
            .min { $0.1 < $1.1 }?.0
    }
}

extension DropElement.Kind {
    var rowID: UUID? { if case .row(let id) = self { id } else { nil } }
}

/// Edge auto-scroll speed in points per second; negative scrolls up.
enum AutoScrollSpeed {
    static let band: CGFloat = 56
    static let maximum: CGFloat = 1400

    /// `visible` is the scroll view's visible area in the same coordinates as `pointer`.
    static func velocity(pointer: CGFloat, visibleMinY: CGFloat, visibleMaxY: CGFloat) -> CGFloat {
        let top = pointer - visibleMinY
        let bottom = visibleMaxY - pointer
        if top < band { return -maximum * curve(top) }
        if bottom < band { return maximum * curve(bottom) }
        return 0
    }

    private static func curve(_ distance: CGFloat) -> CGFloat {
        let t = 1 - min(max(distance, 0), band) / band
        return t * t
    }
}
