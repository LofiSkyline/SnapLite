import CoreGraphics
import CoreImage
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

            lazy var ciContext = CIContext(options: [.useSoftwareRenderer: false])

            for item in annotations {
                switch item.tool {
                case .mosaic:
                    drawMosaic(item: item, baseImage: baseImage, scaleX: scaleX, scaleY: scaleY, in: context, ciContext: ciContext)
                case .rect:
                    drawRect(item: item, in: context)
                case .ellipse:
                    drawEllipse(item: item, in: context)
                case .arrow:
                    drawArrow(item: item, in: context)
                case .pen:
                    drawPen(item: item, in: context)
                case .step:
                    drawStep(item: item, in: context)
                case .text:
                    drawTextCallout(item: item, in: context)
                case .replaceCharacter:
                    CharacterEditing.draw(item, base: baseImage, scaleX: scaleX, scaleY: scaleY, in: context)
                }
            }

            context.restoreGState()
            return context.makeImage()
        }
    }

    private static func drawRect(item: AnnotationItem, in ctx: CGContext) {
        let rect = item.boundingRect
        guard rect.width > 1, rect.height > 1 else { return }
        let radius = min(8.0, min(rect.width, rect.height) * 0.25)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(item.color.withAlpha(0.08).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(item.color.cgColor)
        ctx.setLineWidth(item.lineWidth)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawEllipse(item: AnnotationItem, in ctx: CGContext) {
        let rect = item.boundingRect
        guard rect.width > 1, rect.height > 1 else { return }
        ctx.saveGState()
        ctx.setFillColor(item.color.withAlpha(0.06).cgColor)
        ctx.fillEllipse(in: rect)
        ctx.setStrokeColor(item.color.cgColor)
        ctx.setLineWidth(item.lineWidth)
        ctx.strokeEllipse(in: rect)
        ctx.restoreGState()
    }

    private static func drawArrow(item: AnnotationItem, in ctx: CGContext) {
        guard let start = item.points.first?.cgPoint,
              let end = item.points.last?.cgPoint,
              hypot(end.x - start.x, end.y - start.y) > 4 else {
            return
        }
        let angle = atan2(end.y - start.y, end.x - start.x)
        let headLength = max(12.0, item.lineWidth * 4.2)
        let headAngle: CGFloat = .pi / 6.2

        ctx.saveGState()
        ctx.setStrokeColor(item.color.cgColor)
        ctx.setFillColor(item.color.cgColor)
        ctx.setLineWidth(item.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Subtle shaft stopping slightly before tip
        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * headLength * 0.55,
            y: end.y - sin(angle) * headLength * 0.55
        )
        ctx.beginPath()
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()

        // Crisp filled arrowhead
        let left = CGPoint(
            x: end.x - headLength * cos(angle - headAngle),
            y: end.y - headLength * sin(angle - headAngle)
        )
        let right = CGPoint(
            x: end.x - headLength * cos(angle + headAngle),
            y: end.y - headLength * sin(angle + headAngle)
        )
        ctx.beginPath()
        ctx.move(to: end)
        ctx.addLine(to: left)
        ctx.addLine(to: right)
        ctx.closePath()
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
        guard let pt = item.points.first?.cgPoint else { return }
        let number = item.stepNumber ?? 1
        let diameter: CGFloat = 26
        let circleRect = CGRect(
            x: pt.x - diameter / 2,
            y: pt.y - diameter / 2,
            width: diameter,
            height: diameter
        )

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: CGColor(gray: 0, alpha: 0.45))
        ctx.setFillColor(item.color.cgColor)
        ctx.fillEllipse(in: circleRect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: circleRect)
        ctx.restoreGState()

        drawFlippedText("\(number)", centeredIn: circleRect, fontSize: 13.5, bold: true, color: RGBAColor.white.cgColor, in: ctx)
    }

    private static func drawTextCallout(item: AnnotationItem, in ctx: CGContext) {
        guard let pt = item.points.first?.cgPoint,
              let text = item.text,
              !text.isEmpty else { return }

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
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 8, cornerHeight: 8, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: CGColor(gray: 0, alpha: 0.4))
        ctx.addPath(pillPath)
        ctx.setFillColor(CGColor(red: 0.09, green: 0.11, blue: 0.15, alpha: 0.9))
        ctx.fillPath()
        ctx.addPath(pillPath)
        ctx.setStrokeColor(item.color.withAlpha(0.75).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        ctx.restoreGState()

        ctx.saveGState()
        // Flip locally so CoreText renders right-side-up inside flipped context
        ctx.translateBy(x: pillRect.minX + padX, y: pillRect.minY + padY + CTFontGetAscent(font))
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        for (index, line) in lines.enumerated() {
            ctx.textPosition = CGPoint(x: 0, y: -CGFloat(index) * lineHeight)
            CTLineDraw(line, ctx)
        }
        ctx.restoreGState()
    }

    private static func drawMosaic(
        item: AnnotationItem,
        baseImage: CGImage,
        scaleX: CGFloat,
        scaleY: CGFloat,
        in ctx: CGContext,
        ciContext: CIContext
    ) {
        let ptRect = item.boundingRect
        guard ptRect.width > 2, ptRect.height > 2 else { return }

        let pixelRect = CGRect(
            x: ptRect.minX * scaleX,
            y: ptRect.minY * scaleY,
            width: ptRect.width * scaleX,
            height: ptRect.height * scaleY
        ).integral.intersection(CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height))

        guard !pixelRect.isEmpty, let cropped = baseImage.cropping(to: pixelRect) else { return }

        let ciInput = CIImage(cgImage: cropped)
        let blockScale = max(10.0, CGFloat(item.lineWidth) * 4.5 * ((scaleX + scaleY) * 0.5))
        guard let filter = CIFilter(name: "CIPixellate") else { return }
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        filter.setValue(blockScale, forKey: kCIInputScaleKey)
        filter.setValue(CIVector(x: ciInput.extent.midX, y: ciInput.extent.midY), forKey: kCIInputCenterKey)
        guard let output = filter.outputImage?.cropped(to: ciInput.extent),
              let pixellated = ciContext.createCGImage(output, from: ciInput.extent) else {
            return
        }

        ctx.saveGState()
        let clipPath = CGPath(roundedRect: ptRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.addPath(clipPath)
        ctx.clip()
        // Flip back locally so CGContext.draw renders crop upright
        ctx.translateBy(x: ptRect.minX, y: ptRect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(pixellated, in: CGRect(x: 0, y: 0, width: ptRect.width, height: ptRect.height))
        ctx.restoreGState()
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
