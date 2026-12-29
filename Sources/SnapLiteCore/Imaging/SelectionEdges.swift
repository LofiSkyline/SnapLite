import Accelerate
import CoreGraphics
import Foundation
import simd

enum SelectionEdges {
    /// Keep the geometry from each mask separate until the full display has
    /// been analyzed. Small fragments and dividers are layout hints only.
    struct Layout {
        var outlines: [CGRect] = []
        var text: [CGRect] = []
        var fragments: [CGRect] = []
        var dividers: [CGRect] = []
        var illustrations: [CGRect] = []
        var markers: [CGRect] = []
    }

    static func detect(image: CGImage, size: CGSize) -> [CGRect] {
        let layout = analyze(image: image, size: size)
        return layout.outlines + layout.text
    }

    static func analyze(image: CGImage, size: CGSize) -> Layout {
        // Use at most one sample per logical point and cap work on very large displays.
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return Layout() }
        let scale = min(1, 1920 / max(size.width, size.height))
        let w = min(image.width, Int((size.width * scale).rounded()))
        let h = min(image.height, Int((size.height * scale).rounded()))
        guard w >= 16, h >= 12, !Task.isCancelled,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
              let data = context.data else { return Layout() }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let strong = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: w * h)
        let extra = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: w * h)
        defer { strong.deallocate(); extra.deallocate() }
        let grid = SelectionGrid(width: w, height: h, xScale: size.width / CGFloat(w), yScale: size.height / CGFloat(h))
        let weakCount = withExtendedLifetime(context) {
            grid.edges(data.assumingMemoryBound(to: SIMD4<UInt8>.self), strong: strong, weak: extra)
        }
        guard !Task.isCancelled else { return Layout() }
        // Preserve strong text and control outlines. Only faint contours with
        // enough perimeter to form a control get their own connected-component scan.
        var layout = Layout()
        if weakCount >= 2 * (6 + 5) { grid.regions(in: extra, mode: .faint, layout: &layout) }
        guard !Task.isCancelled else { return Layout() }
        func buffer(_ base: UnsafeMutableRawPointer?) -> vImage_Buffer {
            vImage_Buffer(data: base, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
        }
        // Only strong edges participate in joining neighbouring text.
        var source = buffer(strong.baseAddress)
        var joinedMask = buffer(extra.baseAddress)
        let flags = vImage_Flags(kvImageNoFlags)
        let joined = vImageMax_Planar8(&source, &joinedMask, nil, 0, 0, 1, 9, flags) == kvImageNoError
        grid.regions(in: strong, mode: .outline, layout: &layout)
        if joined && !Task.isCancelled { grid.regions(in: extra, mode: .text, layout: &layout) }
        return Task.isCancelled ? Layout() : layout
    }
}

private struct SelectionGrid {
    let width: Int
    let height: Int
    let xScale: CGFloat
    let yScale: CGFloat

    /// Reuse two columns of each 3×3 neighbourhood. A change in any channel
    /// counts, including colour changes that are invisible in greyscale.
    func edges(_ pixels: UnsafePointer<SIMD4<UInt8>>, strong: UnsafeMutableBufferPointer<UInt8>,
               weak: UnsafeMutableBufferPointer<UInt8>) -> Int {
        var weakCount = 0
        for y in 0..<height {
            if y.isMultiple(of: 32), Task.isCancelled { return 0 }
            let row = y * width
            let above = max(0, row - width)
            let below = min(row + width, (height - 1) * width)
            @inline(__always)
            func column(_ x: Int) -> (low: SIMD4<UInt8>, high: SIMD4<UInt8>) {
                let a = pixels[above + x], b = pixels[row + x], c = pixels[below + x]
                return (pointwiseMin(a, pointwiseMin(b, c)), pointwiseMax(a, pointwiseMax(b, c)))
            }
            var middle = column(0), left = middle
            for x in 0..<width {
                let right = column(min(width - 1, x + 1))
                let low = pointwiseMin(left.low, pointwiseMin(middle.low, right.low))
                let high = pointwiseMax(left.high, pointwiseMax(middle.high, right.high))
                let contrast = (high &- low).max()
                left = middle
                middle = right
                // The bands overlap to keep anti-aliased corners connected.
                // The weak mask never joins neighbouring glyphs.
                strong[row + x] = contrast >= 12 ? 1 : 0
                weak[row + x] = contrast >= 6 && contrast < 18 ? 1 : 0
                weakCount += Int(weak[row + x])
            }
        }
        return weakCount
    }

    enum Mode { case outline, faint, text }

    /// Trace connected edges in horizontal runs. Work storage scales with
    /// pending runs rather than the area of a large photograph or panel.
    func regions(in mask: UnsafeMutableBufferPointer<UInt8>, mode: Mode, layout: inout SelectionEdges.Layout) {
        var stack: [Int] = []
        for seed in mask.indices where mask[seed] == 1 {
            if Task.isCancelled { return }
            var left = width, right = 0, top = height, bottom = 0, count = 0
            stack.append(seed)
            while let pixel = stack.popLast() {
                guard mask[pixel] == 1 else { continue }
                let y = pixel / width, row = y * width
                if y.isMultiple(of: 64), Task.isCancelled { return }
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
            let pad = mode == .text ? 5 : 1
            let w = right - left - 2 * pad, h = bottom - top - 2
            let span = CGFloat(w) * xScale, depth = CGFloat(h) * yScale
            let minX = left == 0 ? 0 : left + pad
            let maxX = right == width ? width : right - pad
            let minY = top == 0 ? 0 : top + 1
            let maxY = bottom == height ? height : bottom - 1
            let box = CGRect(x: CGFloat(minX) * xScale, y: CGFloat(minY) * yScale,
                             width: CGFloat(maxX - minX) * xScale, height: CGFloat(maxY - minY) * yScale)
            if mode == .text {
                guard w > 0, h > 0, depth <= 60, count > w * h / 3 else { continue }
                if span >= max(44, 2.2 * depth), depth >= 11, w >= 6, h >= 5 {
                    layout.text.append(box)
                } else if span >= 7, depth >= 7, depth <= 36, span >= depth * 0.55,
                          layout.fragments.count < 2048 {
                    layout.fragments.append(box)
                }
            } else {
                if (span >= 40 && depth <= 3) || (depth >= 40 && span <= 3) {
                    if layout.dividers.count < 1024 { layout.dividers.append(box) }
                    continue
                }
                guard min(span, depth) >= 11, w >= 6, h >= 5 else { continue }
                // Reject stray strokes and clusters that have no enclosing border.
                guard count >= 2 * (w + h) else { continue }
                // Faint edges must describe a sparse outline supported by
                // all four sides. A textured or noisy fill alone will fail.
                let faint = mode == .faint
                if faint && count > 8 * (w + h) { continue }
                let requiredX = max(2, w / (faint ? 2 : 4))
                let requiredY = max(2, h / (faint ? 3 : 5))
                let topCount = (left..<right).count { mask[top * width + $0] != 0 }
                let bottomCount = (left..<right).count { mask[(bottom - 1) * width + $0] != 0 }
                let leftCount = (top..<bottom).count { mask[$0 * width + left] != 0 }
                let rightCount = (top..<bottom).count { mask[$0 * width + right - 1] != 0 }
                if min(topCount, bottomCount) >= requiredX, min(leftCount, rightCount) >= requiredY {
                    if span >= 18 { layout.outlines.append(box) }
                    if (12..<22).contains(depth), (0.78...1.25).contains(span / depth),
                       layout.markers.count < 512 { layout.markers.append(box) }
                } else if !faint, min(span, depth) >= 22, count > w * h / 2, layout.illustrations.count < 256 {
                    // A textured thumbnail may not have a rectangular stroke.
                    layout.illustrations.append(box)
                }
            }
        }
    }
}
