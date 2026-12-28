import CoreGraphics
import XCTest
@testable import SnapLiteCore

final class AnnotationGeometryTests: XCTestCase {
    private func item(_ tool: AnnotationTool, _ points: [(Double, Double)], text: String? = nil) -> AnnotationItem {
        AnnotationItem(tool: tool, color: .orange, lineWidth: 4,
                       points: points.map { CodablePoint(x: $0.0, y: $0.1) },
                       text: text, stepNumber: tool == .step ? 3 : nil)
    }

    func testClosedShapesIncludeInteriorsAndRespectCurves() {
        let box = [(120.0, 100.0), (20.0, 20.0)]
        for tool in [AnnotationTool.rect, .ellipse, .mosaic] {
            let shape = item(tool, box)
            XCTAssertTrue(shape.contains(CGPoint(x: 70, y: 60)))
            XCTAssertTrue(shape.contains(CGPoint(x: 16, y: 60)))
            XCTAssertFalse(shape.contains(CGPoint(x: 11, y: 60)))
        }
        XCTAssertFalse(item(.ellipse, box).contains(CGPoint(x: 22, y: 22)))
        XCTAssertFalse(item(.rect, [(5, 5), (5, 5)]).contains(CGPoint(x: 5, y: 5)))
    }

    func testArrowIncludesHeadAndPenFollowsSegments() {
        let arrow = item(.arrow, [(10, 20), (100, 20)])
        XCTAssertTrue(arrow.contains(CGPoint(x: 40, y: 20), tolerance: 0))
        XCTAssertTrue(arrow.contains(CGPoint(x: 87, y: 26), tolerance: 0))
        XCTAssertGreaterThan(arrow.visualBounds.height, 14)
        XCTAssertFalse(arrow.contains(CGPoint(x: 40, y: 29)))
        XCTAssertFalse(item(.arrow, [(1, 1), (2, 2)]).contains(CGPoint(x: 1, y: 1)))
        let pen = item(.pen, [(0, 0), (0, 0), (100, 100), (200, 0)])
        XCTAssertTrue(pen.contains(CGPoint(x: 50, y: 54)))
        XCTAssertTrue(pen.contains(CGPoint(x: 201, y: 3)))
        XCTAssertFalse(pen.contains(CGPoint(x: 100, y: 30)))
    }

    func testBadgesAndMultilineTextHaveRealHitAreas() {
        let step = item(.step, [(80, 90)])
        XCTAssertTrue(step.contains(CGPoint(x: 92, y: 90), tolerance: 0))
        XCTAssertFalse(step.contains(CGPoint(x: 92, y: 102), tolerance: 0))
        let text = item(.text, [(50, 60)], text: "a\n\n较长的第二段")
        let box = text.visualBounds
        XCTAssertGreaterThan(box.height, 45)
        XCTAssertGreaterThan(box.width, 60)
        XCTAssertTrue(text.contains(CGPoint(x: box.maxX - 10, y: box.maxY - 8), tolerance: 0))
        XCTAssertFalse(text.contains(CGPoint(x: box.maxX + 10, y: box.midY)))
    }

    func testTranslationPreservesShapeAndStopsAtSelectionEdges() {
        let selection = CGRect(x: 400, y: 100, width: 300, height: 160)
        for tool in [AnnotationTool.rect, .ellipse, .pen, .arrow, .step, .text, .mosaic] {
            let shape = item(tool, [(470, 130), (510, 160)], text: "说明")
            let result = shape.translated(by: CGSize(width: 900, height: -900), within: selection)
            XCTAssertEqual(result.visualBounds.maxX, selection.maxX, accuracy: 0.01)
            XCTAssertEqual(result.visualBounds.minY, selection.minY, accuracy: 0.01)
            var expected = shape
            expected.points = shape.points.map {
                CodablePoint(x: $0.x + (selection.maxX - shape.visualBounds.maxX),
                             y: $0.y + (selection.minY - shape.visualBounds.minY))
            }
            XCTAssertEqual(result, expected)
        }
    }

    func testClippedAndOversizedItemsDoNotJump() {
        let selection = CGRect(x: 50, y: 50, width: 100, height: 100)
        let wide = item(.mosaic, [(30, 45), (180, 70)])
        XCTAssertEqual(wide.translated(by: .zero, within: selection), wide)
        let right = wide.translated(by: CGSize(width: 200, height: -5), within: selection)
        XCTAssertEqual(right.visualBounds.minX, 50)
        XCTAssertEqual(right.visualBounds.minY, 45)
        let left = wide.translated(by: CGSize(width: -200, height: 2), within: selection)
        XCTAssertEqual(left.visualBounds.maxX, 150)
        XCTAssertEqual(left.visualBounds.minY, 47)
        let glyph = item(.replaceCharacter, [(60, 60), (80, 80)], text: "字")
        XCTAssertFalse(glyph.contains(CGPoint(x: 70, y: 70)))
        XCTAssertEqual(glyph.translated(by: CGSize(width: 5, height: 5), within: selection), glyph)
    }

    func testPreviewRejectsPixelEffectsBeforeDrawingAnything() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                           bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.clear(CGRect(x: 0, y: 0, width: 64, height: 64))
        defer { withExtendedLifetime(ctx) {} }
        let bytes = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        let alpha = (32 * 64 + 32) * 4 + 3
        let badge = item(.step, [(32, 32)])
        for tool in [AnnotationTool.mosaic, .replaceCharacter] {
            XCTAssertFalse(AnnotationRenderer.drawVectorPreview([badge, item(tool, [(5, 5), (10, 10)])], in: ctx))
            XCTAssertEqual(bytes[alpha], 0)
        }
        XCTAssertTrue(AnnotationRenderer.drawVectorPreview([badge], in: ctx))
        XCTAssertGreaterThan(bytes[alpha], 0)
    }
}
