import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import SnapLite

final class RecordingTests: XCTestCase {
    func testAnimatedGIFRoundTripsWithPerFrameTiming() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let encoder = try GIFEncoder(url: url)
        let canvas = try XCTUnwrap(CGContext(
            data: nil, width: 64, height: 50, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for (index, time) in [0.0, 0.12, 0.39].enumerated() {
            canvas.setFillColor(gray: CGFloat(index) / 2, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: 64, height: 50))
            encoder.append(try XCTUnwrap(canvas.makeImage()), at: time)
        }
        try encoder.finish(at: 0.55)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 3)
        let props = CGImageSourceCopyProperties(source, nil) as? [String: Any]
        let gif = props?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
        XCTAssertEqual(gif?[kCGImagePropertyGIFLoopCount as String] as? Int, 0)

        for (index, expected) in [0.12, 0.27, 0.16].enumerated() {
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil))
            XCTAssertEqual(image.width, 64)
            XCTAssertEqual(image.height, 50)
            let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
            let gif = props?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let delay = try XCTUnwrap(gif?[kCGImagePropertyGIFDelayTime as String] as? Double)
            XCTAssertEqual(delay, expected, accuracy: 0.011)
        }
    }

    func testNoFramesCannotReportSavedGIF() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let encoder = try GIFEncoder(url: url)
        XCTAssertThrowsError(try encoder.finish(at: 0))
    }

    func testPauseRemovesOnlyThePausedDuration() {
        var clock = RecordingClock()
        XCTAssertEqual(clock.time(at: 100), 100)
        clock.setPaused(true, at: 102)
        clock.setPaused(true, at: 103)
        XCTAssertNil(clock.time(at: 108))
        XCTAssertEqual(clock.end(at: 112), 102)
        clock.setPaused(false, at: 115)
        XCTAssertEqual(clock.time(at: 116), 103)
        clock.setPaused(true, at: 117)
        clock.setPaused(false, at: 120)
        XCTAssertEqual(clock.end(at: 121), 105)
    }
}
