import CoreGraphics
import Foundation

/// Geometry uses the same flipped, point-based coordinates as the capture canvas.
public enum SelectionHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, move

    public static func hitTest(_ point: CGPoint, in rect: CGRect, tolerance: CGFloat) -> Self? {
        let margin = max(0, tolerance)
        guard !rect.isEmpty,
              point.x >= rect.minX - margin, point.x <= rect.maxX + margin,
              point.y >= rect.minY - margin, point.y <= rect.maxY + margin else { return nil }

        // For very small selections keep the centre available for moving.
        let dx = min(margin, rect.width / 3)
        let dy = min(margin, rect.height / 3)
        let left = point.x <= rect.minX + dx
        let right = point.x >= rect.maxX - dx
        if point.y <= rect.minY + dy { return left ? .topLeft : right ? .topRight : .top }
        if point.y >= rect.maxY - dy { return left ? .bottomLeft : right ? .bottomRight : .bottom }
        if left { return .left }
        if right { return .right }
        return .move
    }

    /// Apply the total drag delta to the initial selection, keeping opposite edges fixed.
    public func adjusting(_ rect: CGRect, delta: CGSize, within bounds: CGRect, minimum: CGFloat) -> CGRect {
        guard !bounds.isEmpty, !rect.isEmpty else { return .zero }
        let width = min(rect.width, bounds.width)
        let height = min(rect.height, bounds.height)
        var x0 = max(bounds.minX, min(rect.minX, bounds.maxX - width))
        var y0 = max(bounds.minY, min(rect.minY, bounds.maxY - height))
        if self == .move {
            return CGRect(
                x: max(bounds.minX, min(x0 + delta.width, bounds.maxX - width)),
                y: max(bounds.minY, min(y0 + delta.height, bounds.maxY - height)),
                width: width, height: height
            )
        }

        var x1 = x0 + width
        var y1 = y0 + height
        let size = max(0, minimum)
        switch self {
        case .left, .topLeft, .bottomLeft:
            x0 = max(bounds.minX, min(x0 + delta.width, x1 - size))
        case .right, .topRight, .bottomRight:
            x1 = min(bounds.maxX, max(x1 + delta.width, x0 + size))
        default: break
        }
        switch self {
        case .top, .topLeft, .topRight:
            y0 = max(bounds.minY, min(y0 + delta.height, y1 - size))
        case .bottom, .bottomLeft, .bottomRight:
            y1 = min(bounds.maxY, max(y1 + delta.height, y0 + size))
        default: break
        }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

/// A frozen display in local, top-left points. Windows arrive front to back.
/// System geometry is usable immediately, before any image analysis finishes.
public struct SmartSelection: Sendable {
    private let canvas: CGRect
    private let windows: [CGRect]
    private var regions: [CGRect] = []
    private var groups: [BorderlessGroup] = []

    public init(canvasSize: CGSize, windows: [CGRect]) {
        guard canvasSize.width.isFinite, canvasSize.height.isFinite,
              canvasSize.width > 0, canvasSize.height > 0 else {
            self.canvas = .zero
            self.windows = []
            return
        }
        let frame = CGRect(origin: .zero, size: canvasSize)
        canvas = frame
        self.windows = windows.compactMap { window in
            let rect = frame.intersection(window)
            return rect.width >= 10 && rect.height >= 10 ? rect : nil
        }
    }

    public init(image: CGImage, canvasSize: CGSize, windows: [CGRect]) {
        self.init(canvasSize: canvasSize, windows: windows)
        self = analyzing(image)
    }

    /// Run off the main thread. A local pass can seed a later full-display pass.
    public func analyzing(_ image: CGImage, near point: CGPoint? = nil) -> SmartSelection {
        guard !canvas.isEmpty, !Task.isCancelled else { return self }
        var result = self
        guard let point else {
            let layout = SelectionEdges.analyze(image: image, size: canvas.size)
            result.regions += layout.outlines
            result.regions += layout.text
            result.groups = BorderlessGroups.detect(layout, canvas: canvas, windows: windows)
            return result
        }
        guard canvas.contains(point) else { return self }
        let w = min(canvas.width, 512), h = min(canvas.height, 384)
        guard w * h < canvas.width * canvas.height * 0.5 else { return self }
        // Match the point grid of the full pass even when the pointer is
        // between two logical points on a Retina screen.
        let local = CGRect(x: min(max(0, (point.x - w / 2).rounded()), canvas.width - w),
                           y: min(max(0, (point.y - h / 2).rounded()), canvas.height - h), width: w, height: h)
        let sx = CGFloat(image.width) / canvas.width, sy = CGFloat(image.height) / canvas.height
        let pixels = local.applying(CGAffineTransform(scaleX: sx, y: sy)).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let crop = image.cropping(to: pixels) else { return self }
        let area = pixels.applying(CGAffineTransform(scaleX: 1 / sx, y: 1 / sy))
        let hits = SelectionEdges.detect(image: crop, size: area.size)
        for box in hits {
            // Never turn the edge of the temporary crop into an apparent control.
            if (pixels.minX > 0 && box.minX < 2) || (pixels.minY > 0 && box.minY < 2) ||
                (pixels.maxX < CGFloat(image.width) && box.maxX > area.width - 2) ||
                (pixels.maxY < CGFloat(image.height) && box.maxY > area.height - 2) { continue }
            result.regions.append(box.offsetBy(dx: area.minX, dy: area.minY))
        }
        return result
    }

    public func frontWindow(at point: CGPoint) -> CGRect? {
        windows.first { $0.contains(point) }
    }

    /// Only the first window containing the pointer can own the current target.
    /// Keep its exact bounds in preference to nearby detected outlines.
    public func candidates(at point: CGPoint) -> [CGRect] {
        targets(at: point).choices
    }

    /// Keep wheel order geometric. The initial hover may prefer a paragraph
    /// over its smaller line without hiding either choice.
    public func targets(at point: CGPoint) -> (choices: [CGRect], preferred: CGRect?) {
        guard canvas.contains(point) else { return ([], nil) }
        let index = windows.firstIndex { $0.contains(point) }
        let front = index.map { windows[$0] }
        let limit = (front ?? canvas).insetBy(dx: -2, dy: -2)
        let occluders = windows.prefix(index ?? windows.count)
        var hits: [CGRect] = []
        func visible(_ box: CGRect) -> Bool {
            limit.contains(box) && !Self.similar(box, front ?? canvas) &&
                !occluders.contains { $0.intersects(box.insetBy(dx: 1, dy: 1)) }
        }
        func add(_ box: CGRect) {
            guard box.contains(point), visible(box), !hits.contains(where: { Self.similar($0, box) }) else { return }
            hits.append(box)
        }
        var preferred: CGRect?
        var fullLine: CGRect?
        for group in groups {
            guard (group.block ?? group.paragraph).contains(point) else { continue }
            if let block = group.block { add(block) }
            if let image = group.attachment { add(image) }
            let text = group.paragraph
            guard text.contains(point), visible(text) else { continue }
            if let line = group.lines.first(where: { $0.contains(point) }) {
                fullLine = line
                add(line)
            }
            add(text)
            if group.prefersParagraph(at: point),
               preferred.map({ text.width * text.height < $0.width * $0.height }) ?? true {
                preferred = text
            }
        }
        for box in regions where box.contains(point) {
            // A word or cropped local fragment inside an assembled line should
            // not introduce an extra, surprising wheel step.
            if let fullLine, fullLine.insetBy(dx: -2, dy: -2).contains(box) { continue }
            add(box)
        }
        hits.sort { $0.width * $0.height < $1.width * $1.height }
        if let front, front != canvas { hits.append(front) }
        hits.append(canvas)
        return (hits, preferred)
    }

    private static func similar(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3 &&
        abs(a.maxX - b.maxX) <= 3 && abs(a.maxY - b.maxY) <= 3
    }
}
