import CoreGraphics
import Foundation
import SnapLiteCore
import Testing
@testable import SnapLite

@Suite
struct DesktopSnapshotTests {
    private func display(_ id: UInt32, _ frame: CGRect, scale: CGFloat, level: CGFloat) throws -> DisplaySnapshot {
        let width = Int(frame.width * scale), height = Int(frame.height * scale)
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(gray: level, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Deliberately asymmetric: the top quarter is always white.
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: height * 3 / 4, width: width, height: height / 4))
        return DisplaySnapshot(image: try #require(ctx.makeImage()), screenFrame: frame,
                               backingScaleFactor: scale, displayID: id)
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let cut = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let ctx = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cut, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return try withExtendedLifetime(ctx) {
            Array(UnsafeBufferPointer(start: try #require(ctx.data).assumingMemoryBound(to: UInt8.self), count: 4))
        }
    }

    @Test func negativeOriginAndMixedRetinaDisplaySeam() throws {
        let left = try display(2, CGRect(x: -80, y: 0, width: 80, height: 100), scale: 1, level: 0)
        let right = try display(1, CGRect(x: 0, y: 0, width: 100, height: 100), scale: 2, level: 0.5)
        let screen = DesktopSnapshot(displays: [right, left])
        #expect(screen.point(fromScreen: CGPoint(x: -30, y: 90)) == CGPoint(x: 50, y: 10))
        let rect = CGRect(x: 64, y: 10, width: 48, height: 40)
        #expect(screen.singleDisplay(for: rect) == nil)
        let crop = try #require(screen.crop(rect))
        #expect(crop.width == 96 && crop.height == 80)
        #expect(try pixel(crop, 31, 0)[0] == 255)
        #expect(try pixel(crop, 32, 0)[0] == 255)
        #expect(try pixel(crop, 31, 79) == [0, 0, 0, 255])
        #expect(try pixel(crop, 32, 79)[0] == 128)
        let single = CGRect(x: 94, y: 22, width: 20, height: 10)
        let target = try #require(screen.singleDisplay(for: single))
        #expect(target.local == CGRect(x: 14, y: 22, width: 20, height: 10))
        #expect(target.snapshot.displayID == 1)
        #expect(screen.crop(single)?.width == 40)
        #expect(screen.crop(CGRect(x: 0, y: 0, width: 80, height: 50))?.width == 80)
    }

    @Test func stackedDisplaysLeaveTransparentGapsInCorrectPosition() throws {
        let main = try display(1, CGRect(x: 0, y: 0, width: 120, height: 80), scale: 1, level: 0.5)
        let top = try display(2, CGRect(x: 30, y: 80, width: 90, height: 40), scale: 1, level: 0)
        let screen = DesktopSnapshot(displays: [main, top])
        let full = try #require(screen.crop(screen.bounds))
        #expect(full.width == 120 && full.height == 120)
        #expect(try pixel(full, 0, 0)[3] == 0)
        #expect(try pixel(full, 30, 0)[0] == 255)
        #expect(try pixel(full, 30, 39)[0] == 0)
        #expect(try pixel(full, 30, 40)[0] == 255)
        #expect(try pixel(full, 30, 119)[0] == 128)
        #expect(screen.crop(CGRect(x: 0, y: 0, width: 10, height: 28)) == nil)
    }

    @Test @MainActor func selectionSharesResultUntilPixelsChange() async throws {
        let screen = DesktopSnapshot(displays: [try display(1, CGRect(x: 0,y: 0,width: 100,height: 80),scale: 2,level: 0)])
        var starts = 0
        let content = SelectionContent(desktop: screen) { image in
            starts += 1
            return OCRJob(image: image) { _ in OCRResult(lines: []) }
        }
        let initial = CGRect(x: 10, y: 8, width: 35, height: 30)
        content.select(initial)
        let first = try #require(content.recognize())
        content.select(initial)
        #expect(content.recognize() === first)
        #expect(starts == 1)
        #expect(first.image.width == 70)
        content.select(initial.offsetBy(dx: 12, dy: 0))
        await #expect(throws: CancellationError.self) { _ = try await first.result() }
        let next = try #require(content.recognize())
        #expect(starts == 2)
        content.add(AnnotationItem(tool: .rect, color: .red, lineWidth: 2,
                                   points: [CodablePoint(x: 23, y: 10), CodablePoint(x: 40, y: 20)]))
        await #expect(throws: CancellationError.self) { _ = try await next.result() }
        let revised = try #require(content.recognize())
        #expect(content.takeRecognition() === revised)
        content.select(nil)
        #expect(try await revised.result().text.isEmpty)
        #expect(starts == 3)
        #expect(content.image() == nil)
    }
}
