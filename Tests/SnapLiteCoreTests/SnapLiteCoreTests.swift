import CoreGraphics
import XCTest
@testable import SnapLiteCore

final class SnapLiteCoreTests: XCTestCase {
    func testAnnotationDocumentUndoRedoAndSteps() {
        var doc = AnnotationDocument()
        XCTAssertFalse(doc.canUndo)
        XCTAssertEqual(doc.nextStepNumber, 1)

        doc.add(AnnotationItem(tool: .step, color: .red, lineWidth: 2, points: [CodablePoint(x: 10, y: 10)]))
        doc.add(AnnotationItem(tool: .step, color: .blue, lineWidth: 2, points: [CodablePoint(x: 40, y: 40)]))
        XCTAssertEqual(doc.items.count, 2)
        XCTAssertEqual(doc.items[0].stepNumber, 1)
        XCTAssertEqual(doc.items[1].stepNumber, 2)

        XCTAssertTrue(doc.undo())
        XCTAssertEqual(doc.items.count, 1)
        XCTAssertTrue(doc.canRedo)

        XCTAssertTrue(doc.redo())
        XCTAssertEqual(doc.items.count, 2)
    }

    func testAnnotationRendererProducesOutput() throws {
        let base = try makeSolidImage(width: 240, height: 160, r: 0.1, g: 0.12, b: 0.18)
        let items: [AnnotationItem] = [
            AnnotationItem(tool: .rect, color: .red, lineWidth: 3, points: [CodablePoint(x: 20, y: 20), CodablePoint(x: 180, y: 120)]),
            AnnotationItem(tool: .arrow, color: .orange, lineWidth: 3, points: [CodablePoint(x: 30, y: 30), CodablePoint(x: 120, y: 90)]),
            AnnotationItem(tool: .step, color: .blue, lineWidth: 2, points: [CodablePoint(x: 30, y: 30)], stepNumber: 1),
            AnnotationItem(tool: .mosaic, color: .white, lineWidth: 2, points: [CodablePoint(x: 100, y: 40), CodablePoint(x: 160, y: 80)]),
            AnnotationItem(tool: .text, color: .red, lineWidth: 2, points: [CodablePoint(x: 50, y: 100)], text: "逐帧释放")
        ]

        // Stress loop ensures cached CoreText fonts never crash on repeated renders
        for _ in 0..<20 {
            let rendered = AnnotationRenderer.render(baseImage: base, annotations: items, canvasSize: CGSize(width: 240, height: 160))
            let img = try XCTUnwrap(rendered)
            XCTAssertEqual(img.width, 240)
            XCTAssertEqual(img.height, 160)
        }
    }

    func testBeautifyRendererPaddingAndAspectRatio() throws {
        let base = try makeSolidImage(width: 200, height: 100, r: 0.2, g: 0.4, b: 0.8)
        let settings = BeautifySettings(
            background: .sonomaIndigo,
            padding: 40,
            cornerRadius: 12,
            shadowIntensity: 0.6,
            aspectRatio: .auto,
            autoBalance: true,
            privacyBlur: false
        )
        let out = try XCTUnwrap(BeautifyRenderer.render(sourceImage: base, settings: settings))
        XCTAssertEqual(out.width, 280)
        XCTAssertEqual(out.height, 180)

        var squareSettings = settings
        squareSettings.aspectRatio = .square
        let squareOut = try XCTUnwrap(BeautifyRenderer.render(sourceImage: base, settings: squareSettings))
        XCTAssertEqual(squareOut.width, squareOut.height)
        XCTAssertGreaterThanOrEqual(squareOut.width, 280)
    }

    func testScrollStitcherDetectsStickyHeaderAndStitches() throws {
        let frame1 = try makeStripedScrollFrame(width: 120, height: 120, stickyHeaderRows: 16, contentOffset: 0)
        let frame2 = try makeStripedScrollFrame(width: 120, height: 120, stickyHeaderRows: 16, contentOffset: 32)

        let stitcher = ScrollStitcher()
        let r1 = stitcher.append(frame: frame1)
        XCTAssertTrue(r1.didAppend)
        XCTAssertEqual(r1.status, .initial)
        XCTAssertEqual(r1.totalPixelHeight, 120)

        let r2 = stitcher.append(frame: frame2)
        XCTAssertTrue(r2.didAppend)
        XCTAssertEqual(r2.status, .appended)
        XCTAssertTrue(stitcher.stickyHeaderDetected)
        XCTAssertEqual(r2.deltaY, 32)
        XCTAssertEqual(r2.totalPixelHeight, 152)
        XCTAssertEqual(r2.sliceCount, 2)
        XCTAssertNotNil(stitcher.finalizeImage())
    }

    func testScrollStitcherIgnoresStationaryDuplicateFrames() throws {
        let frame = try makeStripedScrollFrame(width: 120, height: 120, stickyHeaderRows: 16, contentOffset: 0)
        let stitcher = ScrollStitcher()
        XCTAssertTrue(stitcher.append(frame: frame).didAppend)

        for _ in 0..<5 {
            let r = stitcher.append(frame: frame)
            XCTAssertFalse(r.didAppend)
            XCTAssertEqual(r.status, .stationary)
        }
        XCTAssertEqual(stitcher.sliceCount, 1)
        XCTAssertEqual(stitcher.totalPixelHeight, 120)
    }

    func testScrollRejectsFalseOverlapAndRecoversAtRealContent() throws {
        let capture = ScrollStitcher()
        for (offset, expectedHeight) in [(0, 120), (32, 152), (152, 152), (56, 176), (88, 208)] {
            let frame = try makeStripedScrollFrame(width: 120, height: 120, stickyHeaderRows: 16, contentOffset: offset)
            let result = capture.append(frame: frame)
            if offset == 152 { XCTAssertEqual(result.status, .noOverlap) }
            XCTAssertEqual(result.totalPixelHeight, expectedHeight)
        }
    }

    func testScrollStitcherPreventsDuplicateOnReverseAndRescroll() throws {
        let stitcher = ScrollStitcher()
        let offsets = [0, 32, 64, 20, 48, 88]
        let frames = try offsets.map {
            try makeStripedScrollFrame(width: 120, height: 120, stickyHeaderRows: 16, contentOffset: $0)
        }

        XCTAssertEqual(stitcher.append(frame: frames[0]).status, .initial)
        XCTAssertEqual(stitcher.append(frame: frames[1]).status, .appended)
        XCTAssertEqual(stitcher.append(frame: frames[2]).status, .appended)
        XCTAssertEqual(stitcher.totalPixelHeight, 184) // 120 + 32 + 32

        // Scroll back up to 20 -> rejected as duplicate/reverse
        let rev = stitcher.append(frame: frames[3])
        XCTAssertFalse(rev.didAppend)
        XCTAssertEqual(rev.status, .duplicateOrReverse)
        XCTAssertEqual(stitcher.totalPixelHeight, 184)

        // Scroll down to 48 (still behind high-water mark 64!) -> rejected
        let rescrollOld = stitcher.append(frame: frames[4])
        XCTAssertFalse(rescrollOld.didAppend)
        XCTAssertEqual(rescrollOld.status, .duplicateOrReverse)
        XCTAssertEqual(stitcher.totalPixelHeight, 184)

        // Scroll to 88 -> only appends the 24 new pixels past high-water mark 64!
        let beyond = stitcher.append(frame: frames[5])
        XCTAssertTrue(beyond.didAppend)
        XCTAssertEqual(beyond.status, .appended)
        XCTAssertEqual(beyond.deltaY, 24)
        XCTAssertEqual(stitcher.totalPixelHeight, 208)
    }

    func testMemoryMonitorReportsPositiveFootprint() {
        let mb = MemoryMonitor.currentFootprintMB()
        XCTAssertGreaterThan(mb, 0.1)
    }

    // MARK: - Helpers

    private func makeSolidImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func makeStripedScrollFrame(
        width: Int,
        height: Int,
        stickyHeaderRows: Int,
        contentOffset: Int
    ) throws -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))

        for screenY in stickyHeaderRows..<height {
            let docY = screenY + contentOffset
            let band = docY / 8
            let luma = CGFloat((band * 37) % 220 + 20) / 255.0
            let blue = CGFloat((band * 73) % 200 + 30) / 255.0
            ctx.setFillColor(CGColor(red: luma, green: luma * 0.85, blue: blue, alpha: 1))
            let cgY = height - 1 - screenY
            ctx.fill(CGRect(x: 0, y: cgY, width: width, height: 1))
        }

        ctx.setFillColor(CGColor(red: 0.08, green: 0.1, blue: 0.14, alpha: 1))
        ctx.fill(CGRect(x: 0, y: height - stickyHeaderRows, width: width, height: stickyHeaderRows))

        return try XCTUnwrap(ctx.makeImage())
    }
}
