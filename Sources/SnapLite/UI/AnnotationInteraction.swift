import CoreGraphics
import Foundation
import SnapLiteCore

/// Transient hover never changes the item targeted by Backspace. The toolbar
/// keeps its chosen drawing tool throughout a direct edit.
struct AnnotationInteraction {
    private(set) var selectedID: UUID?
    private(set) var hoveredID: UUID?

    struct Target {
        let item: AnnotationItem
        let handle: AnnotationHandle
    }

    mutating func select(_ item: AnnotationItem?) {
        selectedID = item?.id
        hoveredID = nil
    }

    mutating func reconcile(items: [AnnotationItem], in rect: CGRect) {
        hoveredID = nil
        if let selectedID, !items.contains(where: { $0.id == selectedID && $0.visualBounds.intersects(rect) }) {
            self.selectedID = nil
        }
    }

    /// Resolve both hover and mouse-down from the actual pointer. A press
    /// can arrive before the next coalesced mouse-moved event.
    mutating func target(at point: CGPoint, in rect: CGRect, items: [AnnotationItem],
                         bypass: Bool = false) -> Target? {
        guard !bypass, !items.isEmpty else { hoveredID = nil; return nil }
        var keepHover = false
        for id in [selectedID, hoveredID] {
            guard let id, let item = items.first(where: { $0.id == id }),
                  let controls = AnnotationControls(item, in: rect) else { continue }
            if let handle = controls.hitTest(point) {
                hoveredID = id == selectedID ? nil : id
                return Target(item: item, handle: handle)
            }
            if id == hoveredID { keepHover = controls.containsPointer(point) }
        }
        if rect.contains(point), let item = items.last(where: { $0.contains(point) }) {
            hoveredID = item.id == selectedID ? nil : item.id
            return Target(item: item, handle: .move)
        }
        // Allow crossing empty pixels between an arrow/pen stroke and its
        // grips, without turning those empty pixels into a drag target.
        if !keepHover { hoveredID = nil }
        return nil
    }
}
