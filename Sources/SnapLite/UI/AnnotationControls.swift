import AppKit
import SnapLiteCore

enum AnnotationCorner: Int, CaseIterable {
    case topLeft, topRight, bottomRight, bottomLeft

    func point(in rect: CGRect) -> CGPoint {
        let left = self == .topLeft || self == .bottomLeft
        let top = self == .topLeft || self == .topRight
        return CGPoint(x: left ? rect.minX : rect.maxX, y: top ? rect.minY : rect.maxY)
    }
}

enum AnnotationHandle: Equatable {
    case move
    case scale(AnnotationCorner)
    case rotate
}

/// The outline follows the item's axes. Spacing and hit areas stay in screen
/// points even for a very small item or a high-resolution display.
struct AnnotationControls {
    let corners: [CGPoint]
    let stem: CGPoint
    let knob: CGPoint
    let angle: CGFloat
    enum RotationSide: CaseIterable { case top, bottom, right, left, insideTop, insideLeft }
    let side: RotationSide

    init?(_ item: AnnotationItem, in selection: CGRect, rotationSide: RotationSide? = nil) {
        let bounds = item.untransformedBounds
        guard item.tool != .replaceCharacter, !bounds.isEmpty else { return nil }
        let w = max(11, bounds.width * item.scale / 2 + 5)
        let h = max(11, bounds.height * item.scale / 2 + 5)
        let frame = CGRect(x: -w, y: -h, width: w * 2, height: h * 2)
        let transform = CGAffineTransform(translationX: bounds.midX, y: bounds.midY).rotated(by: item.rotation)
        angle = item.rotation
        corners = AnnotationCorner.allCases.map { $0.point(in: frame).applying(transform) }
        // Use another edge when the top grip would land outside the screen
        // or under the toolbar. Keep the same edge while rotating.
        func endpoints(_ edge: RotationSide) -> (CGPoint, CGPoint) {
            let start: CGPoint, end: CGPoint
            switch edge {
            case .top, .insideTop:
                start = CGPoint(x: 0, y: -h)
                end = CGPoint(x: 0, y: -h + (edge == .top ? -25 : 25))
            case .bottom:
                start = CGPoint(x: 0, y: h)
                end = CGPoint(x: 0, y: h + 25)
            case .left, .insideLeft:
                start = CGPoint(x: -w, y: 0)
                end = CGPoint(x: -w + (edge == .left ? -25 : 25), y: 0)
            case .right:
                start = CGPoint(x: w, y: 0)
                end = CGPoint(x: w + 25, y: 0)
            }
            return (start.applying(transform), end.applying(transform))
        }
        let safe = selection.insetBy(dx: 10, dy: 10)
        side = rotationSide ?? RotationSide.allCases.first { edge in
            if edge == .insideTop && h < 45 || edge == .insideLeft && w < 45 { return false }
            return safe.contains(endpoints(edge).1)
        } ?? .top
        (stem, knob) = endpoints(side)
    }

    func hitTest(_ p: CGPoint) -> AnnotationHandle? {
        if hypot(p.x - knob.x, p.y - knob.y) <= 11 { return .rotate }
        for corner in AnnotationCorner.allCases {
            let c = corners[corner.rawValue]
            if hypot(p.x - c.x, p.y - c.y) <= 8 { return .scale(corner) }
        }
        return nil
    }

    func containsPointer(_ p: CGPoint) -> Bool {
        // Project into the axes of the actual rotated frame, including the
        // narrow bridge between the frame and the rotation knob.
        func within(_ a: CGPoint, _ b: CGPoint, margin: CGFloat, strip: Bool = false) -> Bool {
            let dx = b.x - a.x, dy = b.y - a.y
            let length = hypot(dx, dy)
            guard length > 0 else { return false }
            let x = p.x - a.x, y = p.y - a.y
            let along = (x * dx + y * dy) / length
            return along >= -margin && along <= length + margin &&
                (!strip || abs(x * dy - y * dx) <= margin * length)
        }
        return within(stem, knob, margin: 11, strip: true) ||
            (within(corners[0], corners[1], margin: 8) && within(corners[0], corners[3], margin: 8))
    }

    @MainActor
    func cursor(for handle: AnnotationHandle) -> NSCursor {
        switch handle {
        case .move: return .openHand
        case .rotate: return .crosshair
        case .scale(let corner):
            let base = corner == .topLeft || corner == .bottomRight ? 1 : 3
            let offset = Int((angle.remainder(dividingBy: .pi) / (.pi / 4)).rounded())
            let index = (base + offset + 4) % 4
            let position: [NSCursor.FrameResizePosition] = [.right, .bottomRight, .bottom, .bottomLeft]
            return .frameResize(position: position[index], directions: .all)
        }
    }

    func draw(in ctx: CGContext, selected: Bool) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let white = CGColor(gray: 1, alpha: 1)
        let blue = CGColor(red: 0.035, green: 0.46, blue: 0.98, alpha: 1)
        let outline = CGMutablePath()
        outline.addLines(between: corners)
        outline.closeSubpath()
        outline.move(to: stem)
        outline.addLine(to: knob)
        ctx.setStrokeColor(white)
        ctx.setLineWidth(2.5)
        ctx.addPath(outline)
        ctx.strokePath()
        ctx.setStrokeColor(blue)
        ctx.setLineWidth(1.5)
        if !selected { ctx.setLineDash(phase: 0, lengths: [4, 3]) }
        ctx.addPath(outline)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        ctx.setFillColor(white)
        for p in corners {
            ctx.addEllipse(in: CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9))
            ctx.drawPath(using: .fillStroke)
        }
        ctx.translateBy(x: knob.x, y: knob.y)
        ctx.setStrokeColor(white)
        ctx.setFillColor(blue)
        ctx.addEllipse(in: CGRect(x: -9, y: -9, width: 18, height: 18))
        ctx.drawPath(using: .fillStroke)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addArc(center: .zero, radius: 4, startAngle: .pi / 6, endAngle: 5.85, clockwise: false)
        ctx.strokePath()
        ctx.addLines(between: [CGPoint(x: 0.8, y: -1.4), CGPoint(x: 4, y: -1.4), CGPoint(x: 4, y: -4.6)])
        ctx.strokePath()
    }
}

/// One drag produces one edit. Every preview starts from the original item.
struct AnnotationDrag {
    private let original: AnnotationItem
    private let anchor: CGPoint
    private let selection: CGRect
    let handle: AnnotationHandle
    let rotationSide: AnnotationControls.RotationSide?
    private(set) var preview: AnnotationItem

    init(_ item: AnnotationItem, at point: CGPoint, in selection: CGRect, handle: AnnotationHandle = .move) {
        original = item
        preview = item
        anchor = point
        self.selection = selection
        self.handle = handle
        rotationSide = handle == .rotate ? AnnotationControls(item, in: selection)?.side : nil
    }

    mutating func update(to point: CGPoint, snap: Bool = false) {
        preview = original
        guard original.tool != .replaceCharacter, point != anchor, point.x.isFinite, point.y.isFinite else { return }
        let dx = point.x - anchor.x, dy = point.y - anchor.y
        switch handle {
        case .move:
            preview = original.translated(by: CGSize(width: dx.rounded(), height: dy.rounded()), within: selection)
        case .rotate:
            let box = original.untransformedBounds
            guard !box.isEmpty, hypot(point.x - box.midX, point.y - box.midY) > 1 else { return }
            let from = atan2(anchor.y - box.midY, anchor.x - box.midX)
            let to = atan2(point.y - box.midY, point.x - box.midX)
            var angle = original.rotation + to - from
            if snap {
                let increment = CGFloat.pi / 12
                angle = (angle / increment).rounded() * increment
            }
            angle = angle.remainder(dividingBy: 2 * .pi)
            if abs(angle - original.rotation) > 0.000001 { preview.rotation = angle }
        case .scale(let corner):
            resize(corner, dx: dx, dy: dy)
        }
    }

    private mutating func resize(_ corner: AnnotationCorner, dx: CGFloat, dy: CGFloat) {
        let bounds = original.untransformedBounds
        guard !bounds.isEmpty else { return }
        // Project pointer travel onto the rotated diagonal. The opposite
        // corner stays on the same desktop pixel throughout the drag.
        let grip = corner.point(in: bounds).applying(original.drawingTransform)
        let vx = grip.x - bounds.midX, vy = grip.y - bounds.midY
        let radiusSquared = vx * vx + vy * vy
        guard radiusSquared > 0 else { return }
        let factor = 1 + (dx * vx + dy * vy) / (2 * radiusSquared)
        let fixed = CGPoint(x: bounds.midX - vx, y: bounds.midY - vy)
        let box = original.visualBounds
        var maximum: CGFloat = .infinity
        for (length, room) in [(fixed.x - box.minX, fixed.x - selection.minX),
                               (box.maxX - fixed.x, selection.maxX - fixed.x),
                               (fixed.y - box.minY, fixed.y - selection.minY),
                               (box.maxY - fixed.y, selection.maxY - fixed.y)] where length > 0.000001 {
            maximum = min(maximum, max(1, room / length))
        }
        let minimum = min(1, 8 / (max(bounds.width, bounds.height) * original.scale))
        let ratio = min(maximum, max(minimum, factor))
        guard ratio.isFinite, abs(ratio - 1) > 0.000001 else { return }
        preview.scale = original.scale * ratio
        preview.points = original.points.map {
            CodablePoint(x: $0.x + (ratio - 1) * vx, y: $0.y + (ratio - 1) * vy)
        }
    }
}
