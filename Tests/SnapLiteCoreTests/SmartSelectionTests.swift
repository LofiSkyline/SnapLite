import CoreGraphics
import XCTest
@testable import SnapLiteCore

final class SmartSelectionTests: XCTestCase {
    private let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    private let card = CGRect(x: 70, y: 45, width: 195, height: 145)
    private let button = CGRect(x: 90, y: 74, width: 95, height: 34)

    private func image(scaleX: Int = 1, scaleY: Int = 1, draw: (CGContext) -> Void) throws -> CGImage {
        let canvas = try XCTUnwrap(CGContext(
            data: nil, width: Int(frame.width) * scaleX, height: Int(frame.height) * scaleY,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        canvas.translateBy(x: 0, y: CGFloat(canvas.height))
        canvas.scaleBy(x: CGFloat(scaleX), y: -CGFloat(scaleY))
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(frame)
        draw(canvas)
        return try XCTUnwrap(canvas.makeImage())
    }

    func testNestedCandidatesAreInLogicalPointsAndOrderedByArea() throws {
        let window = CGRect(x: 15, y: 25, width: 300, height: 220)
        for (x, y) in [(1, 1), (2, 2), (3, 2)] {
            let screenshot = try image(scaleX: x, scaleY: y) { context in
                context.setFillColor(gray: 0.6, alpha: 1)
                context.fill(card)
                context.setFillColor(gray: 0.18, alpha: 1)
                context.fill(button)
                context.setFillColor(gray: 1, alpha: 1)
                for i in 0..<8 { context.fill(CGRect(x: 104 + i * 8, y: 85, width: 3, height: 12)) }
            }
            let detector = SmartSelection(image: screenshot, canvasSize: frame.size, windows: [window])
            let run = CGRect(x: 104, y: 85, width: 59, height: 12)
            XCTAssertEqual(detector.candidates(at: CGPoint(x: 105, y: 88)), [run, button, card, window, frame])
            XCTAssertEqual(detector.candidates(at: CGPoint(x: 102, y: 80)), [button, card, window, frame])
            XCTAssertEqual(detector.candidates(at: CGPoint(x: 110, y: 160)), [card, window, frame])
        }
    }

    func testDarkModeRoundedControl() throws {
        let screenshot = try image(scaleX: 2, scaleY: 2) { context in
            context.setFillColor(gray: 0.08, alpha: 1)
            context.fill(frame)
            context.setFillColor(gray: 0.25, alpha: 1)
            context.addPath(CGPath(roundedRect: button, cornerWidth: 10, cornerHeight: 10, transform: nil))
            context.fillPath()
        }
        let detector = SmartSelection(image: screenshot, canvasSize: frame.size, windows: [])
        XCTAssertEqual(detector.candidates(at: CGPoint(x: 120, y: 91)), [button, frame])
    }

    func testWindowGeometryClipsToScreenAndTakesPrecedence() throws {
        let screenshot = try image { context in
            context.setFillColor(gray: 0.2, alpha: 1)
            context.fill(card)
        }
        let window = card.insetBy(dx: -2, dy: -1)
        let spanningWindow = CGRect(x: -100, y: 15, width: 410, height: 400)
        let detector = SmartSelection(image: screenshot, canvasSize: frame.size,
                                      windows: [window, window, spanningWindow, frame])
        XCTAssertEqual(detector.candidates(at: CGPoint(x: 100, y: 95)), [window, frame])
        XCTAssertEqual(detector.candidates(at: CGPoint(x: 40, y: 150)), [spanningWindow.intersection(frame), frame])
    }

    func testFrontWindowWinsBeforeAndAfterLookingAtPixels() throws {
        let front = CGRect(x: 20, y: 30, width: 285, height: 220)
        let back = CGRect(x: 200, y: 90, width: 180, height: 100)
        let shot = try image { ctx in
            ctx.setFillColor(gray: 0.2, alpha: 1)
            ctx.fill(back)
            ctx.setFillColor(gray: 0.8, alpha: 1)
            ctx.fill(front)
        }
        let immediate = SmartSelection(canvasSize: frame.size, windows: [front, back])
        for selector in [immediate, immediate.analyzing(shot)] {
            XCTAssertEqual(selector.candidates(at: CGPoint(x: 250, y: 150)), [front, frame])
            let exposed = CGPoint(x: 350, y: 150)
            XCTAssertEqual(selector.frontWindow(at: exposed), back)
            XCTAssertTrue(selector.candidates(at: exposed).contains(back))
            XCTAssertFalse(selector.candidates(at: exposed).contains(front))
        }
    }

    func testLocalPassMapsRetinaCoordinatesAndRejectsCutOffEdges() throws {
        let size = CGSize(width: 1100, height: 760)
        let context = try XCTUnwrap(CGContext(data: nil, width: 2200, height: 1520,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: 1520)
        context.scaleBy(x: 2, y: -2)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        let panel = CGRect(x: 175, y: 130, width: 670, height: 480)
        let control = CGRect(x: 484, y: 310, width: 106, height: 40)
        context.setFillColor(gray: 0.8, alpha: 1)
        context.fill(panel)
        context.setFillColor(gray: 0.2, alpha: 1)
        context.fill(control)
        let screenshot = try XCTUnwrap(context.makeImage())
        let window = CGRect(x: 20, y: 60, width: 980, height: 630)
        let point = CGPoint(x: 500.5, y: 325)
        let index = SmartSelection(canvasSize: size, windows: [window])
        let local = index.analyzing(screenshot, near: point)
        let display = CGRect(origin: .zero, size: size)
        XCTAssertEqual(index.candidates(at: point), [window, display])
        XCTAssertEqual(local.candidates(at: point), [control, window, display])
        XCTAssertEqual(local.analyzing(screenshot).candidates(at: point), [control, panel, window, display])
    }

    func testDetectedRegionCannotSpanTheCornerOfAnotherWindow() throws {
        let front = CGRect(x: 230, y: 155, width: 150, height: 130)
        let back = CGRect(x: 20, y: 20, width: 330, height: 235)
        // Transparent or rounded corners can leave the old card edge visible
        // in the pixels even though the foreground window covers part of it.
        let shot = try image { ctx in
            ctx.setFillColor(gray: 0.6, alpha: 1)
            ctx.fill(card)
            ctx.setFillColor(gray: 0.15, alpha: 1)
            ctx.fill(button)
        }
        let detector = SmartSelection(image: shot, canvasSize: frame.size, windows: [front, back])
        XCTAssertEqual(detector.candidates(at: CGPoint(x: 120, y: 85)), [button, back, frame])
        XCTAssertEqual(detector.candidates(at: CGPoint(x: 250, y: 170)), [front, frame])
    }

    func testUniformBackgroundHasOnlyRootCandidateAndNoOffscreenTargets() throws {
        let screenshot = try image { _ in }
        let detector = SmartSelection(image: screenshot, canvasSize: frame.size, windows: [])
        XCTAssertEqual(detector.candidates(at: CGPoint(x: 230, y: 160)), [frame])
        XCTAssertTrue(detector.candidates(at: CGPoint(x: -1, y: 100)).isEmpty)
    }

    func testHandlesAlongEdgesAndInside() {
        let rect = CGRect(x: 50, y: 30, width: 150, height: 100)
        let cases: [(CGFloat, CGFloat, SelectionHandle)] = [
            (46, 32, .topLeft), (85, 31, .top), (203, 33, .topRight), (201, 71, .right),
            (200, 130, .bottomRight), (75, 132, .bottom), (52, 134, .bottomLeft),
            (49, 70, .left), (100, 100, .move)
        ]
        for (x, y, handle) in cases {
            XCTAssertEqual(SelectionHandle.hitTest(CGPoint(x: x, y: y), in: rect, tolerance: 5), handle)
        }
        XCTAssertNil(SelectionHandle.hitTest(CGPoint(x: 40, y: 40), in: rect, tolerance: 5))
        let tiny = CGRect(x: 0, y: 0, width: 10, height: 10)
        XCTAssertEqual(SelectionHandle.hitTest(CGPoint(x: 5, y: 5), in: tiny, tolerance: 6), .move)
    }

    func testMovesClampWithoutShrinkingAndResizesKeepTheOppositeSide() {
        let far = CGSize(width: 600, height: 800)
        let near = CGSize(width: -600, height: -800)
        let bounds = CGRect(x: -30, y: 15, width: 400, height: 300)
        XCTAssertEqual(SelectionHandle.move.adjusting(card, delta: far, within: bounds, minimum: 10),
                       CGRect(x: 175, y: 170, width: 195, height: 145))
        XCTAssertEqual(SelectionHandle.move.adjusting(card, delta: near, within: bounds, minimum: 10),
                       CGRect(origin: bounds.origin, size: card.size))
        XCTAssertEqual(SelectionHandle.topLeft.adjusting(card, delta: far, within: bounds, minimum: 10),
                       CGRect(x: 255, y: 180, width: 10, height: 10))
        XCTAssertEqual(SelectionHandle.bottomRight.adjusting(card, delta: near, within: bounds, minimum: 10),
                       CGRect(x: 70, y: 45, width: 10, height: 10))
        XCTAssertEqual(SelectionHandle.right.adjusting(card, delta: far, within: bounds, minimum: 10),
                       CGRect(x: 70, y: 45, width: 300, height: 145))
        XCTAssertEqual(SelectionHandle.top.adjusting(card, delta: near, within: bounds, minimum: 10),
                       CGRect(x: 70, y: 15, width: 195, height: 175))
    }
}
