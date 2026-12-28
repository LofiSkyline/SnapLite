import AppKit

@MainActor
enum SnapLiteIcon {
    // A SwiftPM executable run outside the packaged .app has no icon resources.
    static let application: NSImage = {
        guard let url = Bundle.main.url(forResource: "SnapLite", withExtension: "icns"),
              let icon = NSImage(contentsOf: url) else { return menuBar }
        return icon
    }()

    /// Keep the three corners and flash crisp at menu-bar size. AppKit supplies
    /// the appropriate foreground color, including when the item is highlighted.
    static let menuBar: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(2)
            context.setLineCap(.round)
            func corner(_ x: CGFloat, _ y: CGFloat, dx: CGFloat, dy: CGFloat) {
                context.move(to: CGPoint(x: x + dx, y: y))
                context.addArc(tangent1End: CGPoint(x: x, y: y),
                               tangent2End: CGPoint(x: x, y: y + dy), radius: 2)
                context.addLine(to: CGPoint(x: x, y: y + dy))
            }
            corner(2, 2, dx: 4.5, dy: 4.5)
            corner(2, 16, dx: 4.5, dy: -4.5)
            corner(16, 16, dx: -4.5, dy: -4.5)
            context.strokePath()

            context.setFillColor(NSColor.black.cgColor)
            context.move(to: CGPoint(x: 14, y: 0.25))
            for tip in [CGPoint(x: 17.5, y: 4), CGPoint(x: 14, y: 7.75),
                        CGPoint(x: 10.5, y: 4), CGPoint(x: 14, y: 0.25)] {
                context.addQuadCurve(to: tip, control: CGPoint(x: 14, y: 4))
            }
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "SnapLite"
        return image
    }()
}
