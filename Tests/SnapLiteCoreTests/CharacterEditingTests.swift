import CoreGraphics
import CoreText
import Foundation
import XCTest
@testable import SnapLiteCore

final class CharacterEditingTests: XCTestCase {
    func testMixedLineUsesVariableWidthGraphemesAndSkipsSpaces() throws {
        let text = "中Wi小 1230 世界"
        let sample = try fixture(text)
        let regions = CharacterEditing.characters(in: sample.image, text: text, lineBounds: sample.bounds)
        XCTAssertEqual(regions.map(\.text), text.filter { !$0.isWhitespace }.map(String.init))
        for (left, right) in zip(regions, regions.dropFirst()) {
            XCTAssertLessThanOrEqual(left.bounds.maxX, right.bounds.minX)
        }
        let wide = try XCTUnwrap(regions.first { $0.text == "W" })
        let narrow = try XCTUnwrap(regions.first { $0.text == "i" })
        XCTAssertGreaterThan(wide.bounds.width, narrow.bounds.width * 2)
        let accented = "e\u{301}"
        let single = try fixture(accented)
        XCTAssertEqual(CharacterEditing.characters(in: single.image, text: accented, lineBounds: single.bounds).count, 1)
    }

    func testInvalidOrBlankRegionHasNoTargets() throws {
        let sample = try fixture("图")
        for box in [CGRect.null, .zero, CGRect(x: -90, y: -90, width: 20, height: 30),
                    CGRect(x: 0, y: 0, width: 110, height: 12)] {
            XCTAssertTrue(CharacterEditing.characters(in: sample.image, text: "图", lineBounds: box).isEmpty)
        }
        XCTAssertTrue(CharacterEditing.characters(in: sample.image, text: "   ", lineBounds: sample.bounds).isEmpty)
    }

    func testRetinaEditErasesOriginalInkAndCanBeReplacedAndUndone() throws {
        let text = "日期为2026年"
        let sample = try fixture(text)
        let regions = CharacterEditing.characters(in: sample.image, text: text, lineBounds: sample.bounds)
        let target = try XCTUnwrap(regions.first { $0.text == "6" })
        let box = target.bounds
        let points = [CodablePoint(x: box.minX / 2, y: box.minY / 2), CodablePoint(x: box.maxX / 2, y: box.maxY / 2)]
        let canvas = CGSize(width: sample.image.width / 2, height: sample.image.height / 2)
        func pixels(_ items: [AnnotationItem]) throws -> [UInt8] {
            let image = try XCTUnwrap(AnnotationRenderer.render(baseImage: sample.image, annotations: items, canvasSize: canvas))
            return try rgba(image)
        }
        let original = try pixels([])
        var document = AnnotationDocument()
        let erase = AnnotationItem(tool: .replaceCharacter, color: .red, lineWidth: 1, points: points, text: "", originalText: "6")
        document.add(erase)
        let erased = try pixels(document.items)
        var edit = erase
        edit.text = "4"
        document.add(edit)
        let result = try pixels(document.items)
        XCTAssertNotEqual(erased, original)
        XCTAssertNotEqual(result, original)
        XCTAssertNotEqual(result, erased)
        XCTAssertEqual(result, try pixels([edit]))
        XCTAssertTrue(document.undo())
        XCTAssertEqual(try pixels(document.items), erased)
        XCTAssertTrue(document.redo())
        XCTAssertEqual(try pixels(document.items), result)

        let pristine = try rgba(sample.background)
        var largestError = 0
        var lightInk = 0
        for y in 0..<sample.image.height {
            for x in 0..<sample.image.width {
                let i = (y * sample.image.width + x) * 4
                if box.contains(CGPoint(x: x, y: y)) {
                    largestError = max(largestError, abs(Int(pristine[i]) - Int(erased[i])))
                    if result[i] > 210 && result[i + 1] > 180 && result[i + 2] > 100 { lightInk += 1 }
                } else if original[i..<(i + 4)] != result[i..<(i + 4)] {
                    XCTFail("Changed adjacent pixels at (\(x), \(y))")
                    return
                }
            }
        }
        XCTAssertLessThanOrEqual(largestError, 2)
        XCTAssertGreaterThan(lightInk, 10)
    }

    func testTextCalloutDrawsTheSecondLineBelowTheFirst() throws {
        let sample = try fixture("字")
        var item = AnnotationItem(tool: .text, color: .red, lineWidth: 2,
                                  points: [CodablePoint(x: 180, y: 10)], text: "A")
        let size = CGSize(width: sample.image.width, height: sample.image.height)
        let one = try rgba(XCTUnwrap(AnnotationRenderer.render(baseImage: sample.image, annotations: [item], canvasSize: size)))
        item.text = "A\nB"
        let two = try rgba(XCTUnwrap(AnnotationRenderer.render(baseImage: sample.image, annotations: [item], canvasSize: size)))
        func whitePixels(_ pixels: [UInt8]) -> Int {
            var count = 0
            for y in 32..<55 {
                for x in 185..<215 {
                    let i = (y * sample.image.width + x) * 4
                    if pixels[i] > 160 && pixels[i + 1] > 160 && pixels[i + 2] > 160 { count += 1 }
                }
            }
            return count
        }
        XCTAssertEqual(whitePixels(one), 0)
        XCTAssertGreaterThan(whitePixels(two), 3)
    }

    private func fixture(_ text: String) throws -> (image: CGImage, background: CGImage, bounds: CGRect) {
        let ctx = try bitmap(520, 140)
        for y in 0..<ctx.height {
            ctx.setFillColor(gray: CGFloat(y + 20) / 500, alpha: 1)
            ctx.fill(CGRect(x: 0, y: y, width: ctx.width, height: 1))
        }
        let background = try XCTUnwrap(ctx.makeImage())
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 32, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 0.85, blue: 0.6, alpha: 1)
        ]))
        ctx.textPosition = CGPoint(x: 20, y: 40)
        CTLineDraw(line, ctx)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let bounds = CGRect(x: 20 + ink.minX, y: 100 - ink.maxY, width: ink.width, height: ink.height)
        return (try XCTUnwrap(ctx.makeImage()), background, bounds)
    }

    private func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
        try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func rgba(_ image: CGImage) throws -> [UInt8] {
        let ctx = try bitmap(image.width, image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return try withExtendedLifetime(ctx) {
            Array(UnsafeBufferPointer(start: try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self),
                                      count: ctx.bytesPerRow * ctx.height))
        }
    }
}
