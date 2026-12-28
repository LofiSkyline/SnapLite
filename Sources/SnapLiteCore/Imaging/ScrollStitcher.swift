import CoreGraphics
import Foundation

public enum ScrollStitchStatus: Sendable, Equatable {
    case initial
    case appended
    case stationary
    case duplicateOrReverse
    case noOverlap
    case capacityReached
}

public struct ScrollAppendResult: Sendable, Equatable {
    public let status: ScrollStitchStatus
    public let didAppend: Bool
    /// Number of newly captured rows, regardless of the direction of travel.
    public let deltaY: Int
    public let sliceCount: Int
    public let totalPixelHeight: Int
    public let stickyHeaderRows: Int
}

/// The image is the union of all verified viewports in document order.
/// Keep the two outside half-frames and store only the strips between their
/// centres. This keeps fixed chrome at the outer edges, even when reversing.
public final class ScrollStitcher {
    private struct Anchor {
        let sample: ScrollSample
        let offset: Int
    }

    private struct Edge {
        let anchor: Anchor
        let image: CGImage
    }

    private var upper: Edge?
    private var lower: Edge?
    private var previous: Anchor?
    private var before: [CGImage] = []
    private var after: [CGImage] = []
    private let maximumPixels: Int

    public var sliceCount: Int { upper == nil ? 0 : 1 + before.count + after.count }
    public private(set) var totalPixelHeight = 0
    public private(set) var stickyHeaderDetected = false

    /// Budget for the uncompressed result. Export also needs a separate bitmap.
    public init(maximumPixels: Int = 48 * 1024 * 1024) {
        self.maximumPixels = maximumPixels
    }

    public func reset() {
        upper = nil
        lower = nil
        previous = nil
        before.removeAll()
        after.removeAll()
        totalPixelHeight = 0
        stickyHeaderDetected = false
    }

    @discardableResult
    public func append(frame: CGImage) -> ScrollAppendResult {
        autoreleasepool {
            let w = frame.width, h = frame.height
            guard w > 8, h > 16 else { return result(.noOverlap) }
            guard h <= maximumPixels / w else { return result(.capacityReached) }
            if let upper, upper.image.width != w || upper.image.height != h {
                return result(.noOverlap)
            }
            guard let sample = ScrollSample(frame) else { return result(.noOverlap) }
            guard let upper, let lower, let previous else {
                let anchor = Anchor(sample: sample, offset: 0)
                let edge = Edge(anchor: anchor, image: frame)
                self.upper = edge
                self.lower = edge
                self.previous = anchor
                totalPixelHeight = h
                return result(.initial, added: h)
            }

            // Reacquire either boundary after a jump without replacing a good
            // reference with an unrecognised or partially drawn frame.
            var reference = previous
            var motion = reference.sample.motion(to: sample)
            for edge in [upper, lower] where motion == nil && edge.anchor.offset != previous.offset
                && edge.anchor.offset != reference.offset {
                reference = edge.anchor
                motion = reference.sample.motion(to: sample)
            }
            guard var motion else { return result(.noOverlap) }
            let position = reference.offset + motion.dy
            let anchor = Anchor(sample: sample, offset: position)
            let above = upper.anchor.offset - position
            let below = position - lower.anchor.offset
            let added = max(above, below)
            guard added > 0 else {
                if position == previous.offset { return result(.stationary) }
                self.previous = anchor
                return result(.duplicateOrReverse)
            }
            guard totalPixelHeight + added <= maximumPixels / w else { return result(.capacityReached) }

            // Returning from a previously captured interior viewport: verify
            // the proposed extension against the edge it will actually touch.
            let boundary = above > 0 ? upper.anchor : lower.anchor
            if reference.offset != boundary.offset {
                guard let check = boundary.sample.motion(to: sample),
                      boundary.offset + check.dy == position else { return result(.noOverlap) }
                motion = check
            }
            let topFrame = above > 0 ? frame : lower.image
            let bottomFrame = above > 0 ? upper.image : frame
            guard let strip = middleStrip(topFrame, bottomFrame, added: added, motion: motion) else {
                return result(.noOverlap)
            }
            let edge = Edge(anchor: anchor, image: frame)
            if above > 0 {
                before.append(strip)
                self.upper = edge
            } else {
                after.append(strip)
                self.lower = edge
            }
            self.previous = anchor
            totalPixelHeight += added
            stickyHeaderDetected = stickyHeaderDetected || motion.top >= 4
            return result(.appended, added: added, header: motion.top)
        }
    }

    private func result(_ status: ScrollStitchStatus, added: Int = 0, header: Int = 0) -> ScrollAppendResult {
        ScrollAppendResult(status: status, didAppend: added > 0, deltaY: added, sliceCount: sliceCount,
                           totalPixelHeight: totalPixelHeight, stickyHeaderRows: header)
    }

    private func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private func middleStrip(_ first: CGImage, _ second: CGImage, added: Int, motion: ScrollSample.Motion) -> CGImage? {
        let w = first.width, h = first.height, middle = h / 2
        // Choose a cut in the moving overlap, between the two frame centres.
        let start = max(middle, added + motion.top)
        let end = min(middle + added, h - motion.bottom)
        guard start <= end, let context = bitmap(w, added) else { return nil }
        let cut = (start + end) / 2
        let fromFirst = cut - middle
        let fromSecond = added - fromFirst
        if fromFirst > 0 {
            guard let image = first.cropping(to: CGRect(x: 0, y: middle, width: w, height: fromFirst)) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: fromSecond, width: w, height: fromFirst))
        }
        if fromSecond > 0 {
            guard let image = second.cropping(to: CGRect(x: 0, y: middle - fromSecond, width: w, height: fromSecond)) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: fromSecond))
        }
        // A cropped CGImage can retain the whole input. This bitmap owns only
        // the added pixels, so old stream frames can be released immediately.
        return context.makeImage()
    }

    public func previewImage(maxSize: CGSize) -> CGImage? {
        guard let upper, maxSize.width >= 1, maxSize.height >= 1 else { return nil }
        let scale = min(1, maxSize.width / CGFloat(upper.image.width), maxSize.height / CGFloat(totalPixelHeight))
        return render(width: max(1, Int(CGFloat(upper.image.width) * scale)),
                      height: max(1, Int(CGFloat(totalPixelHeight) * scale)))
    }

    public func finalizeImage() -> CGImage? {
        guard let upper else { return nil }
        if sliceCount == 1 { return upper.image }
        return render(width: upper.image.width, height: totalPixelHeight)
    }

    private func render(width: Int, height: Int) -> CGImage? {
        guard let upper, let lower, let context = bitmap(width, height) else { return nil }
        let w = upper.image.width, h = upper.image.height, mid = h / 2
        guard let top = upper.image.cropping(to: CGRect(x: 0, y: 0, width: w, height: mid)),
              let bottom = lower.image.cropping(to: CGRect(x: 0, y: mid, width: w, height: h - mid)) else { return nil }
        var y = 0
        // Round cumulative boundaries so tiny strips cannot leave empty rows.
        func draw(_ strip: CGImage) {
            let start = y * height / totalPixelHeight
            y += strip.height
            let end = y * height / totalPixelHeight
            guard end > start else { return }
            context.draw(strip, in: CGRect(x: 0, y: height - end, width: width, height: end - start))
        }
        draw(top)
        before.reversed().forEach(draw)
        after.forEach(draw)
        draw(bottom)
        return context.makeImage()
    }
}
