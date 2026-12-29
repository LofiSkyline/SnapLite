import CoreGraphics
import Foundation

/// All rectangles use desktop points. A foreground window change is immediate;
/// only the refinement to a control inside that window waits for the pointer.
struct SnapHover {
    private(set) var rect: CGRect?
    private var pending: (rect: CGRect, deadline: TimeInterval)?
    var deadline: TimeInterval? { pending?.deadline }
    private var choices: [CGRect] = []
    private var window: CGRect?
    private var pinned = false
    private var anchor = CGPoint.zero
    private static let tolerance: CGFloat = 3
    private static let settleDelay: TimeInterval = 0.065

    mutating func update(at point: CGPoint, choices next: [CGRect], window: CGRect?, now: TimeInterval,
                         preferred: CGRect? = nil) {
        guard let smallest = next.first, let display = next.last else {
            self = Self()
            return
        }

        let sameWindow = self.window == window && choices.last == display
        let previous = choices
        self.window = window
        choices = next

        if sameWindow, pinned, let rect, next.contains(rect) { return }
        pinned = false

        if !sameWindow {
            rect = window.flatMap { next.contains($0) ? $0 : nil } ?? display
        } else if let current = rect, !next.contains(current),
                  !current.insetBy(dx: -Self.tolerance, dy: -Self.tolerance).contains(point) {
            // Moving between siblings should show their shared parent while
            // crossing them, rather than flashing each intermediate control.
            rect = next.first { $0.contains(current) && previous.contains($0) } ?? display
        }

        // A paragraph can be the default without displacing its individual
        // lines in the wheel order. A later pass may add a preferred parent.
        let target = preferred.flatMap { next.contains($0) ? $0 : nil } ?? smallest
        if rect == target {
            pending = nil
        } else if !sameWindow || pending?.rect != target ||
                    hypot(point.x - anchor.x, point.y - anchor.y) > Self.tolerance {
            anchor = point
            pending = (target, now + Self.settleDelay)
        }
    }

    mutating func settle(at now: TimeInterval) {
        guard let pending, now >= pending.deadline else { return }
        rect = pending.rect
        self.pending = nil
    }

    /// Wheel steps stop at either end. Tab retains its original cyclic behavior.
    mutating func step(outward: Bool, wrap: Bool) {
        guard let rect, !choices.isEmpty else { return }
        if let index = choices.firstIndex(of: rect) {
            guard choices.count > 1 else { return }
            let next = index + (outward ? 1 : -1)
            let target = wrap ? (next + choices.count) % choices.count : min(max(0, next), choices.count - 1)
            self.rect = choices[target]
        } else {
            // Just outside a small control, its outline may still be held by
            // hysteresis. Include its immediate parent on the first wheel step.
            self.rect = outward ? choices.first(where: { $0.contains(rect) }) ?? choices.last : choices.first
        }
        pending = nil
        pinned = true
    }
}

/// A wheel notch is one step. For a trackpad, accumulate deliberate vertical
/// motion instead of treating every fractional event as a separate gesture.
struct SnapScroll {
    private var distance: CGFloat = 0
    private var lastTime: TimeInterval?

    mutating func step(dx: CGFloat, dy: CGFloat, precise: Bool, now: TimeInterval) -> Bool? {
        guard abs(dy) > abs(dx) else { return nil }
        guard precise else { return dy > 0 }
        if let lastTime, now - lastTime > 0.18 || distance * dy < 0 { distance = 0 }
        lastTime = now
        distance += dy
        guard abs(distance) >= 16 else { return nil }
        distance = 0
        return dy > 0
    }
}
