import CoreGraphics
import CoreText
import Foundation
import XCTest
@testable import SnapLiteCore

final class BorderlessSelectionTests: XCTestCase {
    private let canvas = CGRect(x: 0, y: 0, width: 1080, height: 824)
    private let window = CGRect(x: 32, y: 30, width: 1016, height: 764)

    /// Use real glyphs and punctuation. Assertions probe ink and whitespace
    /// inside each target instead of depending on exact system font metrics.
    private func page(scale: Int, dark: Bool = false) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: Int(canvas.width) * scale,
            height: Int(canvas.height) * scale, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x: 0, y: CGFloat(ctx.height))
        ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        ctx.setFillColor(gray: dark ? 0.1 : 1, alpha: 1)
        ctx.fill(canvas)
        func line(_ x: CGFloat, _ baseline: CGFloat, _ string: String, size: CGFloat = 16) throws {
            let font = try XCTUnwrap(CTFontCreateUIFontForLanguage(.system, size, "zh-Hans" as CFString))
            let text = NSAttributedString(string: string, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: dark ? 1 : 0.1, alpha: 1)
            ])
            ctx.saveGState()
            ctx.translateBy(x: x, y: baseline)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textMatrix = .identity
            CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
            ctx.restoreGState()
        }
        try line(76, 197, "夜间模式下，鼠标落在某一行文字时，先选中整段内容。")
        try line(76, 222, "如果想截取其他部分，可以通过滚轮向上切换到整列。")
        try line(76, 247, "这一步不需要按键盘。")
        try line(76, 289, "新的段落应该单独选中，而不与上文合并。")
        try line(76, 314, "注意保留中文标点，以及最后一行。")
        try line(558, 197, "Move the pointer over a single line of body text.")
        try line(558, 222, "Scroll once to change the selection if necessary.")
        try line(558, 247, "Click to confirm.")
        for y: CGFloat in [408, 607] {
            ctx.setFillColor(gray: 0.5, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: 76, y: y, width: 34, height: 34))
            try line(125, y + 13, "林夏", size: 14)
            try line(184, y + 13, "09:30", size: 12)
            try line(125, y + 40, "这张图里是我们昨天讨论的候选框。鼠标停在正文里，", size: 15)
            try line(125, y + 62, "应该能连同下方的图片一起选中。", size: 15)
        }
        ctx.setFillColor(gray: dark ? 0.22 : 0.88, alpha: 1)
        ctx.fill(CGRect(x: 125, y: 486, width: 308, height: 90))
        return try XCTUnwrap(ctx.makeImage())
    }

    func testPunctuationGapOffersFullLineAndPrefersParagraph() throws {
        let pointer = CGPoint(x: 164, y: 190)
        for scale in [1, 2] {
            let image = try page(scale: scale)
            let index = SmartSelection(canvasSize: canvas.size, windows: [window])
                .analyzing(image, near: pointer).analyzing(image)
            let targets = index.targets(at: pointer)
            let line = try XCTUnwrap(targets.choices.first)
            let paragraph = try XCTUnwrap(targets.preferred)
            XCTAssertTrue(line.contains(CGPoint(x: 85, y: 190)))
            XCTAssertTrue(line.contains(CGPoint(x: 440, y: 190)))
            XCTAssertLessThan(line.maxY, 213)
            XCTAssertTrue(paragraph.contains(line))
            XCTAssertTrue(paragraph.contains(CGPoint(x: 170, y: 242)))
            XCTAssertTrue(targets.choices.contains(paragraph))
            XCTAssertEqual(index.targets(at: CGPoint(x: 201, y: 205)).preferred, paragraph)
        }
    }

    func testWideWhitespaceSeparatesColumnsAndParagraphsInDarkMode() throws {
        for scale in [1, 2] {
            let index = SmartSelection(image: try page(scale: scale, dark: true), canvasSize: canvas.size, windows: [window])
            let left = try XCTUnwrap(index.targets(at: CGPoint(x: 243, y: 215)).preferred)
            let right = try XCTUnwrap(index.targets(at: CGPoint(x: 625, y: 191)).preferred)
            let next = try XCTUnwrap(index.targets(at: CGPoint(x: 133, y: 282)).preferred)
            XCTAssertTrue(right.contains(CGPoint(x: 594, y: 244)))
            XCTAssertTrue(next.contains(CGPoint(x: 165, y: 308)))
            XCTAssertLessThan(left.maxX, right.minX)
            XCTAssertLessThan(left.maxY, next.minY)
            XCTAssertNil(index.targets(at: CGPoint(x: 510, y: 215)).preferred)
            XCTAssertNil(index.targets(at: CGPoint(x: 190, y: 265)).preferred)
        }
    }

    func testMessageIsAnOuterChoiceContainingAvatarAndArtButNotNextPost() throws {
        for scale in [1, 2] {
            let index = SmartSelection(image: try page(scale: scale), canvasSize: canvas.size, windows: [window])
            let targets = index.targets(at: CGPoint(x: 301, y: 442))
            let paragraph = try XCTUnwrap(targets.preferred)
            let avatar = CGPoint(x: 88, y: 424)
            let art = CGPoint(x: 180, y: 517)
            XCTAssertTrue(paragraph.contains(CGPoint(x: 250, y: 464)))
            XCTAssertFalse(paragraph.contains(avatar))
            XCTAssertFalse(paragraph.contains(art))
            let message = try XCTUnwrap(targets.choices.first { $0.contains(avatar) && $0.contains(art) })
            XCTAssertTrue(message.contains(paragraph))
            XCTAssertLessThan(message.maxY, 607)
            XCTAssertTrue(index.candidates(at: art).contains(message))
            let next = index.candidates(at: CGPoint(x: 302, y: 641))
            let other = try XCTUnwrap(next.first { $0.contains(CGPoint(x: 88, y: 622)) })
            XCTAssertGreaterThan(other.minY, message.maxY)
        }
    }

    func testForegroundWindowBreaksAnOtherwiseAlignedParagraph() throws {
        let cover = CGRect(x: 50, y: 203, width: 430, height: 26)
        let index = SmartSelection(image: try page(scale: 2), canvasSize: canvas.size, windows: [cover, window])
        let pointer = CGPoint(x: 164, y: 190)
        let thirdLine = CGPoint(x: 170, y: 242)
        let visible = index.candidates(at: pointer).filter { $0 != window && $0 != canvas }
        XCTAssertFalse(visible.isEmpty)
        for target in visible {
            XCTAssertFalse(target.contains(thirdLine))
        }
        XCTAssertEqual(index.frontWindow(at: CGPoint(x: 200, y: 215)), cover)
    }
}
