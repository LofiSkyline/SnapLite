import CoreGraphics
import XCTest
@testable import SnapLiteCore

final class SelectionEdgesTests: XCTestCase {
    private let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    private let card = CGRect(x: 70, y: 46, width: 220, height: 130)
    private let button = CGRect(x: 90, y: 74, width: 120, height: 34)

    private func detect(scale: Int = 1, draw: (CGContext) -> Void) throws -> [CGRect] {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(frame.width) * scale, height: Int(frame.height) * scale,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ))
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        draw(context)
        return SelectionEdges.detect(image: try XCTUnwrap(context.makeImage()), size: frame.size)
    }

    func testFaintCardAndOnePointRoundedBorderOnLightAndDarkBackgrounds() throws {
        for scale in [1, 2] {
            for (base, level) in [(255, 247), (32, 43)] {
                let regions = try detect(scale: scale) { ctx in
                    ctx.setFillColor(gray: CGFloat(base) / 255, alpha: 1)
                    ctx.fill(frame)
                    ctx.setFillColor(gray: CGFloat(level) / 255, alpha: 1)
                    ctx.fill(card)
                    ctx.setFillColor(gray: CGFloat(base) / 255, alpha: 1)
                    ctx.addPath(CGPath(roundedRect: button, cornerWidth: 9, cornerHeight: 9, transform: nil))
                    ctx.addPath(CGPath(roundedRect: button.insetBy(dx: 1, dy: 1), cornerWidth: 8, cornerHeight: 8, transform: nil))
                    ctx.drawPath(using: .eoFill)
                }
                XCTAssertTrue(regions.contains(card))
                XCTAssertTrue(regions.contains(button))
            }
        }
    }

    func testHueChangeAtNearlyConstantLuminance() throws {
        let regions = try detect { ctx in
            ctx.setFillColor(red: 0.70, green: 0.70, blue: 0.70, alpha: 1)
            ctx.fill(frame)
            ctx.setFillColor(red: 0.74, green: 0.69, blue: 0.68, alpha: 1)
            ctx.fill(card)
        }
        XCTAssertTrue(regions.contains(card))
    }

    func testFaintTextureAndSeparatorsDoNotBecomeControls() throws {
        let regions = try detect { ctx in
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(frame)
            ctx.setFillColor(gray: 247.0 / 255, alpha: 1)
            for x in stride(from: card.minX, to: card.maxX, by: 2) {
                ctx.fill(CGRect(x: x, y: card.minY, width: 1, height: card.height))
            }
            ctx.fill(CGRect(x: 70, y: 205, width: 200, height: 1))
            ctx.fill(CGRect(x: 70, y: 205, width: 1, height: 42))
        }
        XCTAssertTrue(regions.isEmpty)
    }

    func testFaintOutlineDoesNotJoinNeighbouringGlyphs() throws {
        let regions = try detect { ctx in
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(frame)
            ctx.setFillColor(gray: 247.0 / 255, alpha: 1)
            ctx.fill(button)
            ctx.setFillColor(gray: 0.2, alpha: 1)
            for i in 0..<8 { ctx.fill(CGRect(x: 104 + i * 8, y: 85, width: 3, height: 12)) }
        }
        XCTAssertTrue(regions.contains(button))
        XCTAssertTrue(regions.contains(CGRect(x: 104, y: 85, width: 59, height: 12)))
    }
}
