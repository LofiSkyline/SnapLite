import CoreGraphics
import SnapLiteCore

/// Defer replacing the selection until the user finishes a valid new drag.
/// A click keeps the original document, including its undo and redo history.
struct OutsideSelectionGesture {
    static let dragThreshold: CGFloat = 4
    static let minimumSide: CGFloat = 10

    private let start: CGPoint
    private let original: CGRect
    private let bounds: CGRect
    private let resizeHandle: SelectionHandle?
    private(set) var preview: CGRect?

    init?(at point: CGPoint, selection: CGRect, within bounds: CGRect, allowsResize: Bool) {
        guard !selection.isEmpty, !bounds.isEmpty,
              point.x < selection.minX || point.x > selection.maxX ||
              point.y < selection.minY || point.y > selection.maxY else { return nil }
        start = point
        original = selection
        self.bounds = bounds
        resizeHandle = allowsResize ? SelectionHandle.hitTest(point, in: selection, tolerance: 5) : nil
    }

    mutating func update(to point: CGPoint) {
        let dx = point.x - start.x, dy = point.y - start.y
        // Once the pointer has crossed the threshold, returning to the start
        // mustn't reinterpret a drag as a click.
        guard preview != nil || hypot(dx, dy) >= Self.dragThreshold else { return }
        if let resizeHandle {
            preview = resizeHandle.adjusting(original, delta: CGSize(width: dx.rounded(), height: dy.rounded()),
                                             within: bounds, minimum: Self.minimumSide)
        } else {
            preview = CGRect(origin: start, size: CGSize(width: dx, height: dy))
                .standardized.integral.intersection(bounds)
        }
    }

    mutating func finish(at point: CGPoint) -> (rect: CGRect, newSelection: Bool) {
        update(to: point)
        if let preview {
            guard preview.width >= Self.minimumSide, preview.height >= Self.minimumSide else {
                return (original, false)
            }
            return (preview, resizeHandle == nil)
        }
        let expanded = original.union(CGRect(origin: start, size: .zero)).integral.intersection(bounds)
        return (expanded, false)
    }
}
