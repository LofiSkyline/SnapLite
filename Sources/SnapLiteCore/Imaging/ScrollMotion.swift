import CoreGraphics
import Foundation

/// Reduce horizontal detail, but keep one sample row per source pixel. Scaling
/// the vertical axis would lose small scrolls and accumulate rounding errors.
struct ScrollSample {
    struct Motion {
        let dy: Int
        let top: Int
        let bottom: Int
    }

    private let width: Int
    private let height: Int
    private let pixels: [UInt8]

    init?(_ image: CGImage) {
        let w = min(80, image.width), h = image.height
        guard let context = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ), let data = context.data else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        pixels = withExtendedLifetime(context) {
            Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: w * h))
        }
        width = w
        height = h
    }

    /// Calculate the signed displacement from this sample to the next.
    /// A positive value means the viewport moved down the document.
    func motion(to next: ScrollSample) -> Motion? {
        let columns = width - max(1, width / 16) // ignore the moving scrollbar
        func error(_ a: Int, _ b: Int) -> Int {
            var sum = 0
            for x in 0..<columns {
                sum += abs(Int(pixels[a * width + x]) - Int(next.pixels[b * width + x]))
            }
            return sum
        }

        var changed = [Int]()
        changed.reserveCapacity(height)
        var total = 0
        for y in 0..<height {
            let change = error(y, y)
            changed.append(change)
            total += change
        }
        if total <= columns * height / 3 {
            return Motion(dy: 0, top: 0, bottom: 0)
        }

        // Stationary edges are only excluded from the search. The output
        // always uses the actual top and bottom of the two outermost frames.
        var top = 0, bottom = 0
        while top < height * 3 / 10 && changed[top] <= columns { top += 1 }
        while bottom < height / 5 && changed[height - 1 - bottom] <= columns { bottom += 1 }
        let body = height - top - bottom
        let limit = body - max(12, body / 4)
        guard limit > 0 else { return nil }

        // Evaluate a sparse grid at every possible *integer* offset. Vary the
        // column phase to avoid placing all probes in the same text gutters.
        var candidates: [(dy: Int, cost: Double)] = []
        for dy in -limit...limit where dy != 0 {
            let count = body - abs(dy)
            let a = top + max(0, dy), b = top + max(0, -dy)
            let probes = min(count, 40)
            var cost = 0
            for i in 0..<probes {
                let y = ((2 * i + 1) * count) / (2 * probes)
                var x = i % 6
                while x < columns {
                    cost += abs(Int(pixels[(a + y) * width + x]) - Int(next.pixels[(b + y) * width + x]))
                    x += 6
                }
            }
            let score = Double(cost) / Double(probes)
            if candidates.count == 10, let worst = candidates.last, score >= worst.cost { continue }
            let index = candidates.firstIndex(where: { $0.cost > score }) ?? candidates.count
            candidates.insert((dy, score), at: index)
            if candidates.count > 10 { candidates.removeLast() }
        }

        // Check all columns across the overlap, including both ends. Require a
        // substantial improvement over zero shift and reject periodic ties.
        var best: (dy: Int, score: Double)?
        var runnerUp = Double.infinity
        for candidate in candidates {
            let dy = candidate.dy
            let count = body - abs(dy)
            let a = top + max(0, dy), b = top + max(0, -dy)
            var cost = 0, baseline = 0, rows = 0, detail = 0
            for y in stride(from: 0, to: count, by: max(1, count / 480)) {
                cost += error(a + y, b + y)
                baseline += changed[a + y] + changed[b + y]
                // An empty margin "matches" any other empty margin. Require
                // actual vertical features in the shared region as evidence.
                if y > 0 {
                    detail += error(a + y, b)
                }
                rows += 1
            }
            guard baseline > rows * columns, cost * 4 < baseline,
                  detail > max(cost * 2, rows * columns / 2) else { continue }
            let score = Double(cost) / Double(rows * columns)
            if score < (best?.score ?? .infinity) {
                runnerUp = best?.score ?? .infinity
                best = (dy, score)
            } else {
                runnerUp = min(runnerUp, score)
            }
        }
        guard let best, best.score < 4, best.score < runnerUp * 0.85 else {
            // A hover highlight or a blinking caret can change a few rows
            // without moving the page, especially on the final still frame.
            if changed.filter({ $0 > columns }).count <= height / 16, total < columns * height * 2 {
                return Motion(dy: 0, top: 0, bottom: 0)
            }
            return nil
        }
        return Motion(dy: best.dy, top: top, bottom: bottom)
    }
}
