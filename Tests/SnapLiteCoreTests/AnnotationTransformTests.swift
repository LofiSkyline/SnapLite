import CoreGraphics
import Foundation
import XCTest
@testable import SnapLiteCore

final class AnnotationTransformTests: XCTestCase {
    private func box(_ tool: AnnotationTool = .rect) -> AnnotationItem {
        AnnotationItem(tool: tool, color: .red, lineWidth: 4,
                       points: [CodablePoint(x: 50, y: 70), CodablePoint(x: 110, y: 90)])
    }

    func testOldArchivesAndIdentityTransforms() throws {
        var item = box()
        let original = try JSONEncoder().encode(item)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        XCTAssertNil(fields["scale"])
        XCTAssertNil(fields["rotation"])
        let decoded = try JSONDecoder().decode(AnnotationItem.self, from: original)
        XCTAssertEqual(decoded.scale, 1)
        XCTAssertEqual(decoded.rotation, 0)
        XCTAssertTrue(decoded.drawingTransform.isIdentity)
        item.scale = 2.5
        item.rotation = -.pi / 3
        XCTAssertEqual(try JSONDecoder().decode(AnnotationItem.self, from: JSONEncoder().encode(item)), item)
        item.scale = .nan
        item.rotation = .infinity
        XCTAssertEqual(decoded, item)
        var glyph = box(.replaceCharacter)
        glyph.scale = 2
        glyph.rotation = 1
        XCTAssertTrue(glyph.drawingTransform.isIdentity)
        XCTAssertFalse(glyph.contains(CGPoint(x: 80, y: 80)))
    }

    func testRotatedBoundsAndConstantScreenTolerance() {
        var rect = box()
        rect.scale = 2
        rect.rotation = .pi / 2
        let box = rect.visualBounds
        XCTAssertEqual(box.midX, 80, accuracy: 0.001)
        XCTAssertEqual(box.midY, 80, accuracy: 0.001)
        XCTAssertEqual(box.width, 48, accuracy: 0.001)
        XCTAssertEqual(box.height, 128, accuracy: 0.001)
        XCTAssertTrue(rect.contains(CGPoint(x: 80, y: 23)))
        XCTAssertTrue(rect.contains(CGPoint(x: 108, y: 80)))
        XCTAssertFalse(rect.contains(CGPoint(x: 110, y: 80)))
        let moved = rect.translated(by: CGSize(width: 400, height: -400),
                                    within: CGRect(x: 0, y: 0, width: 160, height: 160))
        XCTAssertEqual(moved.visualBounds.maxX, 160, accuracy: 0.001)
        XCTAssertEqual(moved.visualBounds.minY, 0, accuracy: 0.001)
        XCTAssertEqual(moved.rotation, rect.rotation)
        XCTAssertEqual(moved.scale, rect.scale)
    }

    func testShapeHitTestsUseLocalCoordinates() {
        for tool in [AnnotationTool.ellipse, .arrow, .pen, .text, .step, .mosaic] {
            var item = box(tool)
            item.text = "批注\n第二行"
            item.scale = 0.65
            item.rotation = .pi / 3
            let center = CGPoint(x: item.untransformedBounds.midX, y: item.untransformedBounds.midY)
            let local = tool == .arrow ? CGPoint(x: 110, y: 90) : center
            XCTAssertTrue(item.contains(local.applying(item.drawingTransform)), "\(tool)")
            XCTAssertFalse(item.contains(CGPoint(x: 10, y: 10)), "\(tool)")
        }
    }

    func testPreviewAndRetinaExportApplyTransformExactlyOnce() throws {
        let ctx = try canvas()
        let base = try XCTUnwrap(ctx.makeImage())
        var item = box()
        item.scale = 1.5
        item.rotation = .pi / 2
        // A later badge must not inherit the first annotation's transform.
        let step = AnnotationItem(tool: .step, color: .red, lineWidth: 3, points: [CodablePoint(x: 25, y: 25)])
        let items = [item, step]
        ctx.translateBy(x: 0, y: 320)
        ctx.scaleBy(x: 2, y: -2)
        XCTAssertTrue(AnnotationRenderer.drawVectorPreview(items, in: ctx))
        let preview = try XCTUnwrap(ctx.makeImage())
        let exported = try XCTUnwrap(AnnotationRenderer.render(baseImage: base, annotations: items,
                                                               canvasSize: CGSize(width: 160, height: 160)))
        for image in [preview, exported] {
            XCTAssertGreaterThan(try pixel(image, 130, 160)[0], 230)
            XCTAssertEqual(try pixel(image, 100, 160)[3], 0)
            XCTAssertGreaterThan(try pixel(image, 36, 50)[0], 230)
        }
    }

    func testMosaicTransformsOnlyTheMaskAndSamplesTheNewArea() throws {
        let ctx = try canvas()
        // Top and bottom have distinct colors, the original strip is green.
        for (y, color) in [(0, RGBAColor.blue), (130, .green), (190, .red)] {
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: 0, y: y, width: 320, height: 130))
        }
        ctx.setFillColor(gray: 0, alpha: 0.35)
        for x in stride(from: 0, to: 320, by: 2) {
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: 320))
        }
        let base = try XCTUnwrap(ctx.makeImage())
        var mask = box(.mosaic)
        mask.scale = 1.5
        mask.rotation = .pi / 2
        let image = try XCTUnwrap(AnnotationRenderer.render(baseImage: base, annotations: [mask],
                                                            canvasSize: CGSize(width: 160, height: 160)))
        for (y, channel) in [(100, 0), (220, 2)] {
            let left = try pixel(image, 164, y), right = try pixel(image, 165, y)
            XCTAssertEqual(left, right)
            XCTAssertGreaterThan(left[channel], left[1])
        }
        XCTAssertEqual(try pixel(image, 111, 160), try pixel(base, 111, 160))

        // Cross the left edge of the screen. Filtering is axis aligned but
        // must stay inside the slanted outline, even for a partially visible mask.
        mask.rotation = .pi / 4
        mask.points = [CodablePoint(x: -10, y: 70), CodablePoint(x: 50, y: 90)]
        let clipped = try XCTUnwrap(AnnotationRenderer.render(baseImage: base, annotations: [mask],
                                                              canvasSize: CGSize(width: 160, height: 160)))
        XCTAssertEqual(try pixel(clipped, 0, 120), try pixel(clipped, 1, 120))
        XCTAssertGreaterThan(try pixel(clipped, 1, 120)[0], try pixel(clipped, 1, 120)[1])
        XCTAssertEqual(try pixel(clipped, 100, 120), try pixel(base, 100, 120))
        XCTAssertEqual(try pixel(clipped, 101, 120), try pixel(base, 101, 120))
    }

    func testMosaicReplacesTranslucentStripesWithinEachTile() throws {
        let ctx = try canvas()
        for x in 0..<320 {
            ctx.setFillColor(gray: x.isMultiple(of: 2) ? 0 : 1, alpha: 0.5)
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: 320))
        }
        let base = try XCTUnwrap(ctx.makeImage())
        XCTAssertNotEqual(try pixel(base, 164, 160), try pixel(base, 165, 160))
        let image = try XCTUnwrap(AnnotationRenderer.render(baseImage: base, annotations: [box(.mosaic)],
                                                            canvasSize: CGSize(width: 160, height: 160)))
        let tile = try pixel(image, 164, 160)
        XCTAssertEqual(tile, try pixel(image, 165, 160))
        XCTAssertEqual(Int(tile[3]), 128, accuracy: 1)
    }

    private func canvas() throws -> CGContext {
        try XCTUnwrap(CGContext(data: nil, width: 320, height: 320, bitsPerComponent: 8, bytesPerRow: 1280,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let data = try XCTUnwrap(image.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        let offset = y * image.bytesPerRow + 4 * x
        return withExtendedLifetime(data) { Array(UnsafeBufferPointer(start: bytes + offset, count: 4)) }
    }
}
