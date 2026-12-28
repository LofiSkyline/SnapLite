import CoreGraphics

/// Desktop coordinates are points, with a top-left origin. Each display keeps
/// its own backing pixels until a selection is exported.
struct DesktopSnapshot: Sendable {
    struct Tile: Sendable {
        let snapshot: DisplaySnapshot
        let frame: CGRect
    }

    let screenFrame: CGRect
    let tiles: [Tile]
    var bounds: CGRect { CGRect(origin: .zero, size: screenFrame.size) }

    init(displays: [DisplaySnapshot]) {
        let desktop = displays.reduce(CGRect.null) { $0.union($1.screenFrame) }
        screenFrame = desktop
        tiles = displays.map {
            let frame = $0.screenFrame
            return Tile(snapshot: $0, frame: CGRect(x: frame.minX - desktop.minX, y: desktop.maxY - frame.maxY,
                                                    width: frame.width, height: frame.height))
        }
    }

    func point(fromScreen point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - screenFrame.minX, y: screenFrame.maxY - point.y)
    }

    func singleDisplay(for rect: CGRect) -> (snapshot: DisplaySnapshot, local: CGRect)? {
        guard let tile = tiles.first(where: { $0.frame.contains(rect) }) else { return nil }
        return (tile.snapshot, rect.offsetBy(dx: -tile.frame.minX, dy: -tile.frame.minY))
    }

    func scale(for rect: CGRect) -> CGFloat {
        tiles.filter { !$0.frame.intersection(rect).isEmpty }.map(\.snapshot.backingScaleFactor).max() ?? 1
    }

    func crop(_ rect: CGRect) -> CGImage? {
        let selected = rect.standardized.intersection(bounds)
        guard !selected.isEmpty else { return nil }
        let scale = scale(for: selected)
        let width = Int((selected.width * scale).rounded())
        let height = Int((selected.height * scale).rounded())
        // Avoid pathological allocations for distant monitors with mostly empty space.
        guard width > 0, height > 0, width <= 64 * 1024 * 1024 / height,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .none
        var drawn = false
        for tile in tiles {
            let portion = tile.frame.intersection(selected)
            guard !portion.isEmpty else { continue }
            let image = tile.snapshot.image
            let region = portion.offsetBy(dx: -tile.frame.minX, dy: -tile.frame.minY)
                .applying(CGAffineTransform(scaleX: CGFloat(image.width) / tile.frame.width,
                                            y: CGFloat(image.height) / tile.frame.height))
            guard let cut = image.cropping(to: region.integral) else { return nil }
            let x = ((portion.minX - selected.minX) * scale).rounded()
            let y = ((selected.maxY - portion.maxY) * scale).rounded()
            let right = ((portion.maxX - selected.minX) * scale).rounded()
            let top = ((selected.maxY - portion.minY) * scale).rounded()
            ctx.draw(cut, in: CGRect(x: x, y: y, width: right - x, height: top - y))
            drawn = true
        }
        return drawn ? ctx.makeImage() : nil
    }
}
