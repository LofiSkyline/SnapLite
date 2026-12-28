import CoreGraphics
import Foundation
import XCTest
@testable import SnapLiteCore

final class ContinuousScrollTests: XCTestCase {
    func testExtendsBothEndsWithoutDuplicatingRevisitedRows() throws {
        try replay([64, 32, 64, 80, 51, 19, 45, 90, 52, 38])
    }

    func testStickyBarsAppearOnceAfterScrollingBothWays() throws {
        let capture = try replay([120, 90, 60, 90, 120, 150, 180, 150, 115, 90, 55], header: 16, footer: 12)
        XCTAssertTrue(capture.stickyHeaderDetected)
    }

    func testSmallMovementsPreserveSinglePixelRows() throws {
        try replay([64, 65, 67, 70, 68, 66, 63, 62, 65, 68, 71])
    }

    func testOddFrameAndLargeReversalsPreserveBothEdges() throws {
        try replay([80, 144, 100, 47, 112, 170, 100, 32], height: 123, header: 11, footer: 9)
    }

    func testCapacityDoesNotReplaceCapturedRange() throws {
        let page = try makePage(height: 280)
        let capture = ScrollStitcher(maximumPixels: page.width * 160)
        capture.append(frame: try frame(page, at: 60))
        capture.append(frame: try frame(page, at: 20))
        XCTAssertEqual(capture.append(frame: try frame(page, at: 16)).status, .capacityReached)
        XCTAssertEqual(capture.totalPixelHeight, 160)
        try assertPixels(capture.finalizeImage(), equalTo: frame(page, at: 20, height: 160))
    }

    func testRepeatedIdenticalRowsDoNotCauseArbitraryGrowth() throws {
        let canvas = try bitmap(width: 192, height: 160)
        for row in 0..<20 {
            canvas.setFillColor(gray: row.isMultiple(of: 2) ? 0.1 : 0.9, alpha: 1)
            canvas.fill(CGRect(x: 0, y: row * 8, width: 192, height: 8))
        }
        let page = try XCTUnwrap(canvas.makeImage())
        let capture = ScrollStitcher()
        capture.append(frame: try frame(page, at: 0))
        XCTAssertEqual(capture.append(frame: try frame(page, at: 16)).status, .stationary)
        XCTAssertEqual(capture.append(frame: try frame(page, at: 8)).status, .noOverlap)
        XCTAssertEqual(capture.totalPixelHeight, 120)
    }

    func testTallFramesDoNotAccumulateRoundingError() throws {
        try replay(Array(stride(from: 0, through: 1610, by: 161)), height: 1600)
    }

    func testUnrelatedOrResizedFramesDoNotReplaceReliableContent() throws {
        let page = try makePage(height: 600)
        let capture = ScrollStitcher()
        let first = try frame(page, at: 32)
        let second = try frame(page, at: 64)
        capture.append(frame: first)
        capture.append(frame: second)
        XCTAssertEqual(capture.append(frame: second).status, .stationary)
        let blank = try bitmap(width: page.width, height: first.height)
        blank.setFillColor(gray: 1, alpha: 1)
        blank.fill(CGRect(x: 0, y: 0, width: blank.width, height: blank.height))
        for bad in [try frame(page, at: 420), try XCTUnwrap(blank.makeImage()), try frame(page, at: 88, height: 121)] {
            XCTAssertFalse(capture.append(frame: bad).didAppend)
            XCTAssertEqual(capture.totalPixelHeight, 152)
            try assertPixels(capture.finalizeImage(), equalTo: frame(page, at: 32, height: 152))
        }
        XCTAssertTrue(capture.append(frame: try frame(page, at: 88)).didAppend)
        try assertPixels(capture.finalizeImage(), equalTo: frame(page, at: 32, height: 176))
    }

    func testPreviewFitsBoundsAndResetStartsFresh() throws {
        let capture = try replay([64, 32, 64, 80], header: 16, footer: 12)
        let limit = CGSize(width: 48, height: 31)
        let preview = try XCTUnwrap(capture.previewImage(maxSize: limit))
        XCTAssertLessThanOrEqual(preview.width, 48)
        XCTAssertLessThanOrEqual(preview.height, 31)
        let full = try XCTUnwrap(capture.finalizeImage())
        XCTAssertEqual(Double(preview.width), Double(preview.height * full.width) / Double(full.height), accuracy: 1.5)
        capture.reset()
        XCTAssertNil(capture.finalizeImage())
        XCTAssertNil(capture.previewImage(maxSize: limit))
        XCTAssertFalse(capture.stickyHeaderDetected)
        XCTAssertEqual(capture.totalPixelHeight, 0)
        let fresh = try makePage(height: 256)
        XCTAssertEqual(capture.append(frame: fresh).status, .initial)
        try assertPixels(capture.finalizeImage(), equalTo: fresh)
    }

    @discardableResult
    private func replay(_ offsets: [Int], height: Int = 120, header: Int = 0, footer: Int = 0) throws -> ScrollStitcher {
        let page = try makePage(height: height + XCTUnwrap(offsets.max()))
        let capture = ScrollStitcher()
        var earliest = try XCTUnwrap(offsets.first)
        var latest = earliest
        for offset in offsets {
            let shot = try frame(page, at: offset, height: height, header: header, footer: footer)
            let result = capture.append(frame: shot)
            earliest = min(earliest, offset)
            latest = max(latest, offset)
            XCTAssertEqual(result.totalPixelHeight, height + latest - earliest, "Offset \(offset)")
        }
        let expected = try frame(page, at: earliest, height: height + latest - earliest, header: header, footer: footer)
        try assertPixels(capture.finalizeImage(), equalTo: expected)
        return capture
    }

    // A fine row marker plus bands of different heights make the vertical position unambiguous.
    private func makePage(height: Int) throws -> CGImage {
        let canvas = try bitmap(width: 192, height: height)
        for column in 0..<6 {
            var y = 0
            while y < height {
                let rows = column == 0 ? 1 : 3 + (y * 7 + column) % 11
                let marker = y * 97 + column * 41 + (y / 17) * (column + 1)
                let gray = CGFloat(marker % 223 + 16) / 255
                canvas.setFillColor(gray: gray, alpha: 1)
                canvas.fill(CGRect(x: 32 * column, y: height - y - rows, width: 32, height: rows))
                y += rows
            }
        }
        return try XCTUnwrap(canvas.makeImage())
    }

    private func frame(_ page: CGImage, at offset: Int, height: Int = 120, header: Int = 0, footer: Int = 0) throws -> CGImage {
        let area = CGRect(x: 0, y: offset, width: page.width, height: height - header - footer)
        let body = try XCTUnwrap(page.cropping(to: area))
        guard header + footer > 0 else { return body }
        let canvas = try bitmap(width: page.width, height: height)
        canvas.setFillColor(gray: 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: height - header, width: page.width, height: header))
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: page.width, height: footer))
        canvas.draw(body, in: CGRect(x: 0, y: footer, width: page.width, height: body.height))
        return try XCTUnwrap(canvas.makeImage())
    }

    private func bitmap(width: Int, height: Int) throws -> CGContext {
        try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func assertPixels(_ output: CGImage?, equalTo expected: CGImage) throws {
        func raster(_ image: CGImage) throws -> Data {
            let canvas = try bitmap(width: image.width, height: image.height)
            canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return try withExtendedLifetime(canvas) {
                Data(bytes: try XCTUnwrap(canvas.data), count: canvas.bytesPerRow * canvas.height)
            }
        }
        let actual = try XCTUnwrap(output)
        XCTAssertEqual(actual.width, expected.width)
        XCTAssertEqual(actual.height, expected.height)
        let a = try raster(actual)
        let b = try raster(expected)
        if a.count == b.count, a != b, let byte = a.indices.first(where: { a[$0] != b[$0] }) {
            XCTFail("First mismatched row: \(byte / (expected.width * 4))")
        }
    }
}
