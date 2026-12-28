import CoreGraphics
import CoreImage
import Foundation

public enum BeautifyRenderer {
    public struct CanvasLayout: Sendable, Equatable {
        public let canvasSize: CGSize
        public let imageFrame: CGRect
    }

    public static func computeLayout(
        sourceSize: CGSize,
        settings: BeautifySettings
    ) -> CanvasLayout {
        let pad = max(0, CGFloat(settings.padding))
        let minCanvasW = sourceSize.width + pad * 2
        let minCanvasH = sourceSize.height + pad * 2

        var canvasW = minCanvasW
        var canvasH = minCanvasH

        if let targetRatio = settings.aspectRatio.ratio {
            let currentRatio = minCanvasW / max(minCanvasH, 1)
            if currentRatio < targetRatio {
                canvasW = ceil(minCanvasH * CGFloat(targetRatio))
            } else {
                canvasH = ceil(minCanvasW / CGFloat(targetRatio))
            }
        }

        let originX = settings.autoBalance ? (canvasW - sourceSize.width) / 2.0 : pad
        let originY = settings.autoBalance ? (canvasH - sourceSize.height) / 2.0 : pad

        return CanvasLayout(
            canvasSize: CGSize(width: canvasW, height: canvasH),
            imageFrame: CGRect(origin: CGPoint(x: originX, y: originY), size: sourceSize)
        )
    }

    public static func render(
        sourceImage: CGImage,
        settings: BeautifySettings
    ) -> CGImage? {
        autoreleasepool {
            let sourceSize = CGSize(width: sourceImage.width, height: sourceImage.height)
            guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }

            let layout = computeLayout(sourceSize: sourceSize, settings: settings)
            let w = Int(layout.canvasSize.width.rounded())
            let h = Int(layout.canvasSize.height.rounded())
            guard w > 0, h > 0 else { return nil }

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }

            let canvasRect = CGRect(x: 0, y: 0, width: w, height: h)

            // 1. Background (diagonal multi-stop gradient or transparent alpha)
            if settings.background != .transparent {
                let colors = settings.background.gradientColors.map(\.cgColor) as CFArray
                let locations: [CGFloat] = settings.background.gradientColors.count == 3
                    ? [0.0, 0.52, 1.0]
                    : [0.0, 1.0]
                if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
                    ctx.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: 0, y: CGFloat(h)),
                        end: CGPoint(x: CGFloat(w), y: 0),
                        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                    )
                }
            } else {
                ctx.clear(canvasRect)
            }

            // 2. Shadow + rounded clipping path for source screenshot
            let imageRect = layout.imageFrame
            let clampedRadius = min(CGFloat(settings.cornerRadius), min(imageRect.width, imageRect.height) * 0.25)
            let roundedPath = CGPath(
                roundedRect: imageRect,
                cornerWidth: clampedRadius,
                cornerHeight: clampedRadius,
                transform: nil
            )

            let shadowAlpha = min(max(settings.shadowIntensity, 0), 1) * 0.72
            if shadowAlpha > 0.01 {
                let blur = CGFloat(12 + settings.shadowIntensity * 46)
                let offsetY = CGFloat(-6 - settings.shadowIntensity * 16)
                ctx.saveGState()
                ctx.setShadow(
                    offset: CGSize(width: 0, height: offsetY),
                    blur: blur,
                    color: CGColor(red: 0, green: 0, blue: 0, alpha: shadowAlpha)
                )
                ctx.addPath(roundedPath)
                ctx.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1))
                ctx.fillPath()
                ctx.restoreGState()
            }

            // 3. Draw screenshot (optionally applying subtle privacy blur)
            let drawImage: CGImage = settings.privacyBlur
                ? (applyPrivacyBlur(to: sourceImage) ?? sourceImage)
                : sourceImage

            ctx.saveGState()
            ctx.addPath(roundedPath)
            ctx.clip()
            ctx.draw(drawImage, in: imageRect)
            ctx.restoreGState()

            // 4. Crisp 1px inner specular highlight rim
            ctx.saveGState()
            ctx.addPath(roundedPath)
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
            ctx.setLineWidth(1.5)
            ctx.strokePath()
            ctx.restoreGState()

            return ctx.makeImage()
        }
    }

    private static func applyPrivacyBlur(to image: CGImage) -> CGImage? {
        let ciImage = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(ciImage, forKey: kCIInputImageKey)
        filter.setValue(8.0, forKey: kCIInputRadiusKey)
        let context = CIContext()
        guard let output = filter.outputImage?.cropped(to: ciImage.extent) else { return nil }
        return context.createCGImage(output, from: ciImage.extent)
    }
}
