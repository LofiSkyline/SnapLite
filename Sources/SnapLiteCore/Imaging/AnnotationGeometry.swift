import CoreGraphics
import Foundation

extension AnnotationItem {
    /// The local editing box includes the outline but excludes shadows.
    public var untransformedBounds: CGRect {
        switch tool {
        case .arrow:
            guard let arrow else { return .null }
            return arrow.shaft.boundingBoxOfPath.expanded(by: lineWidth / 2)
                .union(arrow.head.boundingBoxOfPath)
        case .pen:
            return points.count >= 2 ? boundingRect.expanded(by: lineWidth / 2) : .null
        case .replaceCharacter:
            return boundingRect
        default:
            guard let shape else { return .null }
            return shape.boundingBoxOfPath.expanded(by: outlineWidth / 2)
        }
    }

    /// Use the same pivot for handles, hit testing, live previews and export.
    public var drawingTransform: CGAffineTransform {
        guard scale != 1 || rotation != 0 else { return .identity }
        return transform(around: untransformedBounds)
    }

    private func transform(around box: CGRect) -> CGAffineTransform {
        guard box.midX.isFinite, box.midY.isFinite else { return .identity }
        return CGAffineTransform(translationX: box.midX, y: box.midY)
            .rotated(by: rotation)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -box.midX, y: -box.midY)
    }

    /// Axis-aligned envelope of the transformed editing box in desktop points.
    public var visualBounds: CGRect {
        let box = untransformedBounds
        guard !box.isNull, scale != 1 || rotation != 0 else { return box }
        return box.applying(transform(around: box))
    }

    /// Hit-test the visible shape, allowing a few extra points around fine lines.
    public func contains(_ point: CGPoint, tolerance: CGFloat = 5) -> Bool {
        let point = point.applying(drawingTransform.inverted())
        let margin = max(0, tolerance) / scale
        switch tool {
        case .arrow:
            guard let arrow else { return false }
            return arrow.head.hits(point, padding: margin)
                || arrow.shaft.hits(point, padding: lineWidth / 2 + margin)
        case .pen:
            // A path can have thousands of points. Test the segments directly
            // rather than allocating a widened outline on every mouse move.
            let radius = lineWidth / 2 + margin
            for (a, b) in zip(points, points.dropFirst()) {
                let dx = b.x - a.x, dy = b.y - a.y
                let x = point.x - a.x, y = point.y - a.y
                let lengthSquared = dx * dx + dy * dy
                let t = lengthSquared == 0 ? 0 : max(0, min(1, (x * dx + y * dy) / lengthSquared))
                let rx = x - t * dx, ry = y - t * dy
                if rx * rx + ry * ry <= radius * radius { return true }
            }
            return false
        case .replaceCharacter:
            // Glyph replacements are tied to the original pixels.
            return false
        default:
            return shape?.hits(point, padding: outlineWidth / 2 + margin) ?? false
        }
    }

    /// Translate the original item as one unit. Never clip individual vertices.
    public func translated(by delta: CGSize, within selection: CGRect) -> AnnotationItem {
        guard tool != .replaceCharacter, !selection.isEmpty, delta != .zero,
              delta.width.isFinite, delta.height.isFinite else { return self }
        let box = visualBounds
        guard !box.isNull else { return self }
        func clamp(_ requested: CGFloat, near: CGFloat, far: CGFloat) -> CGFloat {
            // Keep zero valid for items already partially clipped. For an item
            // wider than the crop, allow panning between its two aligned edges.
            max(min(0, near, far), min(requested, max(0, near, far)))
        }
        let dx = clamp(delta.width, near: selection.minX - box.minX, far: selection.maxX - box.maxX)
        let dy = clamp(delta.height, near: selection.minY - box.minY, far: selection.maxY - box.maxY)
        guard dx != 0 || dy != 0 else { return self }
        var copy = self
        copy.points = points.map { CodablePoint(x: $0.x + dx, y: $0.y + dy) }
        return copy
    }

    var outlineWidth: CGFloat {
        switch tool {
        case .text, .step: return 1.5
        case .mosaic: return 0
        default: return lineWidth
        }
    }

    var shape: CGPath? {
        switch tool {
        case .rect, .ellipse, .mosaic:
            let box = boundingRect
            let minSize: CGFloat = tool == .mosaic ? 2 : 1
            guard min(box.width, box.height) > minSize else { return nil }
            if tool == .ellipse { return CGPath(ellipseIn: box, transform: nil) }
            let radius = tool == .mosaic ? 6 : min(8, min(box.width, box.height) * 0.25)
            return CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
        case .step:
            guard let p = points.first?.cgPoint else { return nil }
            return CGPath(ellipseIn: CGRect(origin: p, size: .zero).expanded(by: 13), transform: nil)
        case .text:
            guard let layout = AnnotationRenderer.calloutLayout(self) else { return nil }
            return layout.path
        case .pen, .arrow, .replaceCharacter:
            return nil
        }
    }

    var arrow: (shaft: CGPath, head: CGPath)? {
        guard let start = points.first?.cgPoint, let end = points.last?.cgPoint,
              hypot(end.x - start.x, end.y - start.y) > 4 else { return nil }
        let angle = atan2(end.y - start.y, end.x - start.x)
        let headLength = max(12.0, lineWidth * 4.2)
        let headAngle: CGFloat = .pi / 6.2
        func behindTip(_ angle: CGFloat, by length: CGFloat) -> CGPoint {
            CGPoint(x: end.x - cos(angle) * length, y: end.y - sin(angle) * length)
        }
        let shaft = CGMutablePath()
        shaft.move(to: start)
        shaft.addLine(to: behindTip(angle, by: headLength * 0.55))
        let head = CGMutablePath()
        head.move(to: end)
        head.addLine(to: behindTip(angle - headAngle, by: headLength))
        head.addLine(to: behindTip(angle + headAngle, by: headLength))
        head.closeSubpath()
        return (shaft, head)
    }
}

private extension CGRect {
    func expanded(by amount: CGFloat) -> CGRect {
        insetBy(dx: -amount, dy: -amount)
    }
}

private extension CGPath {
    func hits(_ point: CGPoint, padding: CGFloat) -> Bool {
        guard boundingBoxOfPath.expanded(by: padding).contains(point) else { return false }
        if contains(point) { return true }
        guard padding > 0 else { return false }
        return copy(strokingWithWidth: 2 * padding, lineCap: .round, lineJoin: .round, miterLimit: 1)
            .contains(point)
    }
}
