import CoreGraphics
import CoreText
import Foundation

/// One visible grapheme in the source image's top-left pixel coordinates.
public struct CharacterRegion: Sendable, Equatable {
    public let text: String
    public let bounds: CGRect
}

public enum CharacterEditing {
    /// Vision's accurate recognizer can return the whole word for any character
    /// in that word. Use Core Text advances as a prior, then split in ink valleys.
    public static func characters(in image: CGImage, text: String, lineBounds: CGRect) -> [CharacterRegion] {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, lineBounds.width >= 1, lineBounds.height >= 1 else { return [] }
        let margin = min(4, ceil(lineBounds.height * 0.08))
        guard let scan = TextRaster(image, rect: lineBounds.insetBy(dx: -1, dy: -margin)) else { return [] }
        let spans = advances(for: line)
        guard !spans.isEmpty, spans.count <= scan.width else { return [] }

        var columns = [Int](repeating: 0, count: scan.width)
        var top = scan.height, bottom = -1
        for y in 0..<scan.height {
            for x in 0..<scan.width where scan.contrast(x, y) >= 15 {
                columns[x] += 1
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
        guard let first = columns.firstIndex(where: { $0 > 0 }),
              let last = columns.lastIndex(where: { $0 > 0 }),
              last - first + 1 >= spans.count else { return [] }

        guard let cuts = boundaries(for: spans, columns: columns, first: first, last: last, height: bottom - top + 1)
        else { return [] }
        var regions: [CharacterRegion] = []
        for i in spans.indices {
            let left = cuts[i], right = cuts[i + 1]
            let range = columns[left..<right]
            if let start = range.firstIndex(where: { $0 > 0 }), let end = range.lastIndex(where: { $0 > 0 }) {
                let x0 = max(left, start - 1), x1 = min(right, end + 2)
                let y0 = max(0, top - 1), y1 = min(scan.height, bottom + 2)
                let bounds = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                regions.append(CharacterRegion(text: spans[i].text, bounds: bounds.offsetBy(dx: scan.rect.minX, dy: scan.rect.minY)))
            }
        }
        return regions
    }

    private struct Span {
        let text: String
        let start: CGFloat
        let end: CGFloat
    }

    /// Select the cuts together. Picking each valley independently can split
    /// the radicals of a Chinese character or skip the "i" in a narrow pair.
    private static func boundaries(
        for spans: [Span], columns: [Int], first: Int, last: Int, height: Int
    ) -> [Int]? {
        let width = last - first + 1
        guard let extent = spans.last?.end, extent > 0 else { return nil }
        let scale = CGFloat(width) / extent
        let radius = min(48, max(3, height / 2, width / spans.count))
        var ink = [Int](repeating: 0, count: columns.count + 1)
        for x in columns.indices { ink[x + 1] = ink[x] + columns[x] }

        var positions = [first]
        var costs: [CGFloat] = [0]
        var parents: [[Int: Int]] = []
        var previousIdeal = CGFloat(first)
        for i in spans.indices {
            let final = i + 1 == spans.count
            let ideal = final ? CGFloat(last + 1)
                : CGFloat(first) + (spans[i].end + spans[i + 1].start) * scale / 2
            let expected = max(1, ideal - previousIdeal)
            let center = min(last + 1 - (spans.count - i - 1), max(first + i + 1, Int(ideal.rounded())))
            let lower = final ? last + 1 : max(first + i + 1, center - radius)
            let upper = final ? last + 1 : min(last + 1 - (spans.count - i - 1), center + radius)
            var nextPositions: [Int] = []
            var nextCosts: [CGFloat] = []
            var parent: [Int: Int] = [:]
            for cut in lower...upper {
                var best = CGFloat.infinity
                for (index, left) in positions.enumerated() where left < cut {
                    let widthError = (CGFloat(cut - left) - expected) / max(3, expected)
                    let empty: CGFloat = ink[cut] == ink[left] ? 100 : 0
                    let cost = costs[index] + 6 * widthError * widthError + empty
                    if cost < best {
                        best = cost
                        parent[cut] = left
                    }
                }
                guard best.isFinite else { continue }
                let crossing = final ? 0 : CGFloat(columns[cut - 1] + columns[cut]) / CGFloat(height)
                let shift = (CGFloat(cut) - ideal) / CGFloat(radius)
                nextPositions.append(cut)
                nextCosts.append(best + crossing * 8 + shift * shift)
            }
            parents.append(parent)
            costs = nextCosts
            positions = nextPositions
            previousIdeal = ideal
        }
        var pos = last + 1
        var cuts = [pos]
        for parent in parents.reversed() {
            guard let left = parent[pos] else { return nil }
            cuts.append(left)
            pos = left
        }
        return cuts.reversed()
    }

    private static func advances(for text: String) -> [Span] {
        AnnotationRenderer.textRenderLock.lock()
        defer { AnnotationRenderer.textRenderLock.unlock() }
        let line = textLine(text, bold: false)
        var pos = 0
        var spans: [Span] = []
        for char in text {
            let value = String(char)
            let start = CTLineGetOffsetForStringIndex(line, pos, nil)
            pos += value.utf16.count
            let end = CTLineGetOffsetForStringIndex(line, pos, nil)
            if !char.isWhitespace {
                spans.append(Span(text: value, start: start, end: end))
            }
        }
        return spans
    }

    private static func textLine(_ text: String, bold: Bool) -> CTLine {
        let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, 48, "zh-Hans" as CFString)
            ?? CTFontCreateWithName("PingFangSC-Regular" as CFString, 48, nil)
        let string = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            NSAttributedString.Key(kCTLigatureAttributeName as String): 0
        ])
        return CTLineCreateWithAttributedString(string)
    }

    /// Read only the selected cell from the current composite so newly added
    /// labels and previous replacements can be edited without a full image copy.
    static func draw(_ item: AnnotationItem, base: CGImage, scaleX: CGFloat, scaleY: CGFloat, in ctx: CGContext) {
        let rect = item.boundingRect.applying(CGAffineTransform(scaleX: scaleX, y: scaleY))
        guard let replacement = item.text, let scan = TextRaster(ctx, rect: rect),
              let background = scan.backgroundImage() else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        // The parent CGContext is in flipped canvas points. Work in physical
        // pixels with a bottom-left origin for Core Graphics and Core Text.
        ctx.translateBy(x: scan.rect.minX / scaleX, y: scan.rect.maxY / scaleY)
        ctx.scaleBy(x: 1 / scaleX, y: -1 / scaleY)
        let cell = CGRect(origin: .zero, size: scan.rect.size)
        ctx.clip(to: cell)
        ctx.interpolationQuality = .none
        ctx.draw(background, in: cell)
        guard let glyph = replacement.first, !glyph.isWhitespace,
              let style = scan.inkStyle() ?? TextRaster(base, rect: rect)?.inkStyle() else { return }

        AnnotationRenderer.textRenderLock.lock()
        defer { AnnotationRenderer.textRenderLock.unlock() }
        let line = textLine(String(glyph), bold: style.bold)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard bounds.width > 0, bounds.height > 0 else { return }
        var source = bounds
        if let original = item.originalText, !original.isEmpty {
            let oldLine = textLine(original, bold: style.bold)
            let oldBounds = CTLineGetBoundsWithOptions(oldLine, .useGlyphPathBounds)
            if oldBounds.height > 0 { source = oldBounds }
        }
        // Keep a common baseline when switching upper/lowercase or punctuation.
        let sy = min(cell.height / bounds.height, style.ink.height / source.height)
        let sx = min(sy, cell.width / bounds.width)
        let desired = cell.height - style.ink.midY + (source.midY - bounds.midY) * sy
        let halfHeight = bounds.height * sy / 2
        let centerY = min(max(halfHeight, desired), cell.height - halfHeight)
        ctx.translateBy(x: cell.midX - bounds.midX * sx, y: centerY - bounds.midY * sy)
        ctx.scaleBy(x: sx, y: sy)
        ctx.setFillColor(style.color)
        ctx.textMatrix = .identity
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
    }
}

/// A small, owned RGBA crop. Top and bottom samples reconstruct the original
/// background column-by-column without bleeding ink from adjacent characters.
private struct TextRaster {
    typealias Pixel = SIMD4<UInt8>
    let rect: CGRect
    let width: Int
    let height: Int
    private let pixels: [Pixel]
    private let offset: Int
    private let top: [SIMD4<Float>]
    private let bottom: [SIMD4<Float>]
    private let distance: Float

    init?(_ image: CGImage, rect: CGRect) {
        self.init(width: image.width, height: image.height, rect: rect) { box, buffer in
            guard let crop = image.cropping(to: box),
                  let canvas = CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height,
                                         bitsPerComponent: 8, bytesPerRow: 4 * crop.width, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            canvas.draw(crop, in: CGRect(origin: .zero, size: box.size))
            return true
        }
    }

    /// AnnotationRenderer owns a premultiplied RGBA bitmap with top-down rows.
    init?(_ context: CGContext, rect: CGRect) {
        self.init(width: context.width, height: context.height, rect: rect) { box, buffer in
            context.flush()
            guard context.bitsPerPixel == 32, let source = context.data, let output = buffer.baseAddress else { return false }
            let size = Int(box.width) * 4
            for y in 0..<Int(box.height) {
                let offset = (Int(box.minY) + y) * context.bytesPerRow + Int(box.minX) * 4
                output.advanced(by: y * size).copyMemory(from: source.advanced(by: offset), byteCount: size)
            }
            return true
        }
    }

    private init?(width imageWidth: Int, height imageHeight: Int, rect input: CGRect,
                  read: (CGRect, UnsafeMutableRawBufferPointer) -> Bool) {
        let full = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
        guard input.minX.isFinite, input.minY.isFinite, input.width.isFinite, input.height.isFinite,
              !input.isNull, !input.isInfinite, !input.isEmpty else { return nil }
        let rect = input.integral.intersection(full)
        guard !rect.isEmpty else { return nil }
        let box = rect.insetBy(dx: 0, dy: -1).intersection(full)
        let w = Int(box.width), h = Int(box.height)
        var bytes = [Pixel](repeating: .zero, count: w * h)
        guard bytes.withUnsafeMutableBytes({ read(box, $0) }) else { return nil }
        self.rect = rect
        width = w
        height = Int(rect.height)
        offset = Int(rect.minY - box.minY)
        pixels = bytes
        top = (0..<w).map { SIMD4<Float>(bytes[$0]) }
        bottom = (0..<w).map { SIMD4<Float>(bytes[(h - 1) * w + $0]) }
        distance = Float(max(1, h - 1))
    }

    private func background(_ x: Int, _ y: Int) -> SIMD4<Float> {
        let fraction = Float(y + offset) / distance
        return top[x] + (bottom[x] - top[x]) * fraction
    }

    func contrast(_ x: Int, _ y: Int) -> Float {
        let pixel = SIMD4<Float>(pixels[(y + offset) * width + x])
        let delta = pixel - background(x, y)
        return max(abs(delta.x), abs(delta.y), abs(delta.z))
    }

    func backgroundImage() -> CGImage? {
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = bitmap.data else { return nil }
        let p = data.bindMemory(to: Pixel.self, capacity: width * height)
        for y in 0..<height {
            for x in 0..<width {
                p[y * width + x] = Pixel(background(x, y).rounded(.toNearestOrAwayFromZero))
            }
        }
        return bitmap.makeImage()
    }

    func inkStyle() -> (color: CGColor, ink: CGRect, bold: Bool)? {
        var maxContrast: Float = 0
        var y0 = height, y1 = -1
        for y in 0..<height {
            for x in 0..<width {
                let c = contrast(x, y)
                guard c >= 15 else { continue }
                maxContrast = max(maxContrast, c)
                y0 = min(y, y0)
                y1 = max(y, y1)
            }
        }
        guard y0 <= y1 else { return nil }
        var sum = SIMD4<Float>.zero
        var count: Float = 0
        var coverage: Float = 0
        for y in y0...y1 {
            for x in 0..<width {
                let intensity = contrast(x, y) / maxContrast
                coverage += intensity
                if intensity >= 0.9 {
                    sum += SIMD4<Float>(pixels[(y + offset) * width + x])
                    count += 1
                }
            }
        }
        let ink = CGRect(x: 0, y: y0, width: width, height: y1 - y0 + 1)
        let color = sum / (255 * max(1, count))
        let cgColor = CGColor(red: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1)
        return (cgColor, ink, coverage > Float(width * height) * 0.36)
    }
}
