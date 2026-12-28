import Accelerate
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

/// Build off the main thread for each frozen desktop. Only the rectangles
/// survive construction, so moving the cursor never reads the source bitmap.
public struct SmartSelection: Sendable {
    private let canvas: CGRect
    private let regions: [CGRect]

    public init(image: CGImage, canvasSize: CGSize, windows: [CGRect]) {
        let frame = CGRect(origin: .zero, size: canvasSize)
        canvas = frame
        guard canvasSize.width.isFinite, canvasSize.height.isFinite,
              canvasSize.width > 0, canvasSize.height > 0 else {
            regions = []
            return
        }

        // Window metadata is exact and takes precedence over nearby detected edges.
        var boxes = windows.compactMap { window -> CGRect? in
            let rect = frame.intersection(window)
            return rect.width >= 10 && rect.height >= 10 ? rect : nil
        }
        boxes += Self.detect(image: image, size: canvasSize)
        regions = boxes
    }

    /// Smallest target first, expanding out to its card, window and the whole screen.
    public func candidates(at point: CGPoint) -> [CGRect] {
        guard canvas.contains(point) else { return [] }
        var hits: [CGRect] = []
        for box in regions where box.contains(point) {
            guard !Self.similar(box, canvas), !hits.contains(where: { Self.similar($0, box) }) else { continue }
            hits.append(box)
        }
        hits.sort { $0.width * $0.height < $1.width * $1.height }
        hits.append(canvas)
        return hits
    }

    private static func similar(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3 &&
        abs(a.maxX - b.maxX) <= 3 && abs(a.maxY - b.maxY) <= 3
    }

    private static func detect(image: CGImage, size: CGSize) -> [CGRect] {
        // Use at most one sample per logical point and cap work on very large displays.
        let scale = min(1, 1920 / max(size.width, size.height))
        let w = min(image.width, Int((size.width * scale).rounded()))
        let h = min(image.height, Int((size.height * scale).rounded()))
        guard w >= 16, h >= 12, !Task.isCancelled,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return [] }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let low = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: w * h)
        let high = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: w * h)
        defer { low.deallocate(); high.deallocate() }
        func buffer(_ base: UnsafeMutableRawPointer?) -> vImage_Buffer {
            vImage_Buffer(data: base, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
        }

        // A 3×3 max/min difference produces an outline on both light and dark themes.
        var source = buffer(data)
        var minima = buffer(low.baseAddress)
        var maxima = buffer(high.baseAddress)
        let flags = vImage_Flags(kvImageNoFlags)
        let success = withExtendedLifetime(context) {
            vImageMin_Planar8(&source, &minima, nil, 0, 0, 3, 3, flags) == kvImageNoError &&
            vImageMax_Planar8(&source, &maxima, nil, 0, 0, 3, 3, flags) == kvImageNoError
        }
        guard success, !Task.isCancelled else { return [] }
        for i in high.indices {
            high[i] = Int(high[i]) - Int(low[i]) >= 12 ? 1 : 0
        }

        // Join neighbouring glyphs only in the second mask. Keeping the original
        // contours separate prevents adjacent controls from becoming one target.
        let joined = vImageMax_Planar8(&maxima, &minima, nil, 0, 0, 1, 9, flags) == kvImageNoError
        let grid = SelectionGrid(width: w, height: h, xScale: size.width / CGFloat(w), yScale: size.height / CGFloat(h))
        var result = grid.regions(in: high, joined: false)
        if joined && !Task.isCancelled { result += grid.regions(in: low, joined: true) }
        return result
    }
}

private struct SelectionGrid {
    let width: Int
    let height: Int
    let xScale: CGFloat
    let yScale: CGFloat

    /// Trace connected edges in horizontal runs. Work storage scales with
    /// pending runs rather than the area of a large photograph or panel.
    func regions(in mask: UnsafeMutableBufferPointer<UInt8>, joined: Bool) -> [CGRect] {
        var result: [CGRect] = []
        var stack: [Int] = []
        for seed in mask.indices where mask[seed] == 1 {
            if Task.isCancelled { return [] }
            var left = width, right = 0, top = height, bottom = 0, count = 0
            stack.append(seed)
            while let pixel = stack.popLast() {
                guard mask[pixel] == 1 else { continue }
                let y = pixel / width, row = y * width
                var x = pixel - row
                while x > 0 && mask[row + x - 1] == 1 { x -= 1 }
                let start = x
                while x < width && mask[row + x] == 1 {
                    let i = row + x
                    mask[i] = 2
                    if y > 0 && mask[i - width] == 1 && (x == start || mask[i - width - 1] != 1) {
                        stack.append(i - width)
                    }
                    if y + 1 < height && mask[i + width] == 1 && (x == start || mask[i + width - 1] != 1) {
                        stack.append(i + width)
                    }
                    x += 1
                }
                count += x - start
                left = min(left, start)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y + 1)
            }

            // Undo the radius of each filter before converting to logical points.
            let pad = joined ? 5 : 1
            let w = right - left - 2 * pad, h = bottom - top - 2
            let span = CGFloat(w) * xScale, depth = CGFloat(h) * yScale
            guard span >= 18, depth >= 11, w >= 6, h >= 5 else { continue }
            if joined {
                // Restrict the joined mask to horizontal, text-like runs.
                guard depth <= 60, span >= max(44, 2.2 * depth), count > w * h / 3 else { continue }
            } else {
                // Reject stray strokes and clusters that have no enclosing border.
                guard count >= 2 * (w + h) else { continue }
                let requiredX = max(2, w / 4), requiredY = max(2, h / 5)
                let topCount = (left..<right).count { mask[top * width + $0] != 0 }
                let bottomCount = (left..<right).count { mask[(bottom - 1) * width + $0] != 0 }
                let leftCount = (top..<bottom).count { mask[$0 * width + left] != 0 }
                let rightCount = (top..<bottom).count { mask[$0 * width + right - 1] != 0 }
                guard min(topCount, bottomCount) >= requiredX, min(leftCount, rightCount) >= requiredY else { continue }
            }
            let minX = left == 0 ? 0 : left + pad
            let maxX = right == width ? width : right - pad
            let minY = top == 0 ? 0 : top + 1
            let maxY = bottom == height ? height : bottom - 1
            result.append(CGRect(x: CGFloat(minX) * xScale, y: CGFloat(minY) * yScale,
                                 width: CGFloat(maxX - minX) * xScale, height: CGFloat(maxY - minY) * yScale))
        }
        return result
    }
}
