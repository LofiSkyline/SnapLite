import CoreGraphics
import CoreText
import Foundation

public enum AnnotationRenderer {
    // Serialize CoreText font/line creation to prevent macOS TAttributes::ApplyFont races
    static let textRenderLock = NSRecursiveLock()
    nonisolated(unsafe) private static var cachedCalloutFont: CTFont?
    nonisolated(unsafe) private static var cachedBadgeFont: CTFont?

    private static func calloutFont() -> CTFont {
        if let f = cachedCalloutFont { return f }
        let f = CTFontCreateUIFontForLanguage(.system, 13, nil)
            ?? CTFontCreateWithName("HelveticaNeue" as CFString, 13, nil)
        cachedCalloutFont = f
        return f
    }

    private static func badgeFont() -> CTFont {
        if let f = cachedBadgeFont { return f }
        let f = CTFontCreateUIFontForLanguage(.emphasizedSystem, 13.5, nil)
            ?? CTFontCreateUIFontForLanguage(.system, 13.5, nil)
            ?? CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 13.5, nil)
        cachedBadgeFont = f
        return f
    }

    /// Renders a base CGImage with vector annotations into a new CGImage.
    /// Annotation coordinates are expected in top-left normalized point space matching `canvasSize`.
    public static func render(
        baseImage: CGImage,
        annotations: [AnnotationItem],
        canvasSize: CGSize
    ) -> CGImage? {
        autoreleasepool {
            let pixelW = baseImage.width
            let pixelH = baseImage.height
            guard pixelW > 0, pixelH > 0 else { return nil }

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let context = CGContext(
                data: nil,
                width: pixelW,
                height: pixelH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }

            // Draw base image upright in CG coordinates (bottom-left origin)
            let imageBounds = CGRect(x: 0, y: 0, width: pixelW, height: pixelH)
            context.draw(baseImage, in: imageBounds)

            guard !annotations.isEmpty else {
                return context.makeImage()
            }

            let safeW = max(canvasSize.width, 1)
            let safeH = max(canvasSize.height, 1)
            let scaleX = CGFloat(pixelW) / safeW
            let scaleY = CGFloat(pixelH) / safeH

            // Flip coordinate system to top-left origin for intuitive annotation math
            context.saveGState()
            context.translateBy(x: 0, y: CGFloat(pixelH))
            context.scaleBy(x: scaleX, y: -scaleY)

            for item in annotations {
                switch item.tool {
                case .mosaic:
                    drawMosaic(item: item, baseImage: baseImage, scaleX: scaleX, scaleY: scaleY, in: context)
                case .replaceCharacter:
                    CharacterEditing.draw(item, base: baseImage, scaleX: scaleX, scaleY: scaleY, in: context)
                default:
                    drawVector(item, in: context)
                }
            }

            context.restoreGState()
            return context.makeImage()
        }
    }

    /// The caller clips to the selection and supplies a top-left coordinate system.
    /// Pixel-based effects require a complete composite in the original z-order.
    public static func drawVectorPreview(_ items: [AnnotationItem], in context: CGContext) -> Bool {
        guard !items.contains(where: { $0.tool == .mosaic || $0.tool == .replaceCharacter }) else { return false }
        for item in items { drawVector(item, in: context) }
        return true
    }

    private static func drawVector(_ item: AnnotationItem, in context: CGContext) {
        let transform = item.drawingTransform
        if !transform.isIdentity {
            context.saveGState()
            context.concatenate(transform)
        }
        defer { if !transform.isIdentity { context.restoreGState() } }
        switch item.tool {
        case .rect, .ellipse: drawShape(item: item, in: context)
        case .arrow: drawArrow(item: item, in: context)
        case .pen: drawPen(item: item, in: context)
        case .step: drawStep(item: item, in: context)
        case .text: drawTextCallout(item: item, in: context)
        case .mosaic, .replaceCharacter: break
        }
    }

    private static func drawShape(item: AnnotationItem, in ctx: CGContext) {
        guard let path = item.shape else { return }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(item.color.withAlpha(item.tool == .rect ? 0.08 : 0.06).cgColor)
        ctx.setStrokeColor(item.color.cgColor)
        ctx.setLineWidth(item.outlineWidth)
        ctx.drawPath(using: .fillStroke)
        ctx.restoreGState()
    }

    private static func drawArrow(item: AnnotationItem, in ctx: CGContext) {
        guard let arrow = item.arrow else { return }
        ctx.saveGState()
        ctx.setStrokeColor(item.color.cgColor)
        ctx.setFillColor(item.color.cgColor)
        ctx.setLineWidth(item.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(arrow.shaft)
        ctx.strokePath()
        ctx.addPath(arrow.head)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private static func drawPen(item: AnnotationItem, in ctx: CGContext) {
        guard item.points.count >= 2 else { return }
        ctx.saveGState()
        ctx.setStrokeColor(item.color.cgColor)
        ctx.setLineWidth(item.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.beginPath()
        ctx.move(to: item.points[0].cgPoint)
        for p in item.points.dropFirst() {
            ctx.addLine(to: p.cgPoint)
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawStep(item: AnnotationItem, in ctx: CGContext) {
        guard let circleRect = item.shape?.boundingBoxOfPath else { return }
        let number = item.stepNumber ?? 1

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: CGColor(gray: 0, alpha: 0.45))
        ctx.setFillColor(item.color.cgColor)
        ctx.fillEllipse(in: circleRect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
        ctx.setLineWidth(item.outlineWidth)
        ctx.strokeEllipse(in: circleRect)
        ctx.restoreGState()

        drawFlippedText("\(number)", centeredIn: circleRect, fontSize: 13.5, bold: true, color: RGBAColor.white.cgColor, in: ctx)
    }

    struct CalloutLayout {
        let path: CGPath
        let baseline: CGPoint
        let lineHeight: CGFloat
        let lines: [CTLine]
    }

    static func calloutLayout(_ item: AnnotationItem) -> CalloutLayout? {
        guard let pt = item.points.first?.cgPoint,
              let text = item.text,
              !text.isEmpty else { return nil }

        textRenderLock.lock()
        defer { textRenderLock.unlock() }
        let font = calloutFont()
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        ]
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map {
            CTLineCreateWithAttributedString(NSAttributedString(string: String($0), attributes: attrs))
        }
        let width = lines.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 0
        let lineHeight = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))

        let padX: CGFloat = 10
        let padY: CGFloat = 6
        let pillRect = CGRect(
            x: pt.x,
            y: pt.y,
            width: max(width + padX * 2, 32),
            height: max(lineHeight * CGFloat(lines.count) + padY * 2, 26)
        )
        return CalloutLayout(
            path: CGPath(roundedRect: pillRect, cornerWidth: 8, cornerHeight: 8, transform: nil),
            baseline: CGPoint(x: pt.x + padX, y: pt.y + padY + CTFontGetAscent(font)),
            lineHeight: lineHeight, lines: lines
        )
    }

    private static func drawTextCallout(item: AnnotationItem, in ctx: CGContext) {
        textRenderLock.lock()
        defer { textRenderLock.unlock() }
        guard let layout = calloutLayout(item) else { return }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: CGColor(gray: 0, alpha: 0.4))
        ctx.addPath(layout.path)
        ctx.setFillColor(CGColor(red: 0.09, green: 0.11, blue: 0.15, alpha: 0.9))
        ctx.fillPath()
        ctx.addPath(layout.path)
        ctx.setStrokeColor(item.color.withAlpha(0.75).cgColor)
        ctx.setLineWidth(item.outlineWidth)
        ctx.strokePath()
        ctx.restoreGState()

        ctx.saveGState()
        // Flip locally so CoreText renders right-side-up inside flipped context
        ctx.translateBy(x: layout.baseline.x, y: layout.baseline.y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        for (index, line) in layout.lines.enumerated() {
            ctx.textPosition = CGPoint(x: 0, y: -CGFloat(index) * layout.lineHeight)
            CTLineDraw(line, ctx)
        }
        ctx.restoreGState()
    }

    private static func drawMosaic(
        item: AnnotationItem,
        baseImage: CGImage,
        scaleX: CGFloat,
        scaleY: CGFloat,
        in ctx: CGContext
    ) {
        // Transform the mask only. Sampling an unrotated crop from the final
        // footprint keeps the source pixels in their original screen positions.
        guard let mask = item.shape else { return }
        var transform = item.drawingTransform
        guard let clipPath = transform.isIdentity ? mask : mask.copy(using: &transform) else { return }
        let ptRect = clipPath.boundingBoxOfPath

        let pixelRect = CGRect(
            x: ptRect.minX * scaleX,
            y: ptRect.minY * scaleY,
            width: ptRect.width * scaleX,
            height: ptRect.height * scaleY
        ).integral.intersection(CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height))

        guard !pixelRect.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.addPath(clipPath)
        ctx.clip()

        // Sample once per block and enlarge without interpolation. This also
        // works in the absence of Core Image's rendering services.
        let block = max(10.0, CGFloat(item.lineWidth) * 4.5 * ((scaleX + scaleY) * 0.5))
        let width = max(1, Int((pixelRect.width / block).rounded()))
        let height = max(1, Int((pixelRect.height / block).rounded()))
        func cover() {
            // Never silently reveal the original if allocation or sampling fails.
            ctx.setFillColor(gray: 0.35, alpha: 1)
            ctx.fill(ptRect)
        }
        guard let cropped = baseImage.cropping(to: pixelRect),
              let tiles = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { cover(); return }
        tiles.interpolationQuality = .high
        tiles.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixellated = tiles.makeImage() else { cover(); return }
        // The actual crop may have been rounded to pixels or clipped at an edge.
        ctx.translateBy(x: pixelRect.minX / scaleX, y: pixelRect.maxY / scaleY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .none
        // Replace the source so translucent tiles cannot reveal the original detail.
        ctx.setBlendMode(.copy)
        ctx.draw(pixellated, in: CGRect(x: 0, y: 0, width: pixelRect.width / scaleX, height: pixelRect.height / scaleY))
    }

    private static func drawFlippedText(
        _ string: String,
        centeredIn rect: CGRect,
        fontSize: CGFloat,
        bold: Bool,
        color: CGColor,
        in ctx: CGContext
    ) {
        textRenderLock.lock()
        defer { textRenderLock.unlock() }
        let font = bold ? badgeFont() : calloutFont()
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ]
        guard let attrStr = CFAttributedStringCreate(nil, string as CFString, attrs as CFDictionary) else {
            return
        }
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)

        ctx.saveGState()
        ctx.translateBy(x: rect.midX - bounds.width / 2 - bounds.minX, y: rect.midY + bounds.height * 0.35)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
