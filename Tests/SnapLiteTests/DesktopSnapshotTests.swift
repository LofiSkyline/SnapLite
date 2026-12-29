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

    @Test @MainActor func outsideClickAcrossDisplaysKeepsInkInDesktopCoordinates() async throws {
        let left = try display(2, CGRect(x: -120, y: 0, width: 120, height: 100), scale: 2, level: 0)
        let right = try display(1, CGRect(x: 0, y: 0, width: 120, height: 100), scale: 1, level: 0)
        let desktop = DesktopSnapshot(displays: [left, right])
        let content = SelectionContent(desktop: desktop) { image in
            OCRJob(image: image) { _ in OCRResult(lines: []) }
        }
        let crop = CGRect(x: 140, y: 40, width: 70, height: 50)
        content.select(crop)
        let mark = AnnotationItem(tool: .rect, color: .red, lineWidth: 3,
                                  points: [CodablePoint(x: 150, y: 50), CodablePoint(x: 172, y: 72)])
        content.add(mark)
        let before = try #require(content.recognize())
        #expect(before.image.width == 70)
        #expect(try pixel(before.image, 10, 20)[0] > 225)

        let click = desktop.point(fromScreen: CGPoint(x: -40, y: 80))
        var press = try #require(OutsideSelectionGesture(at: click, selection: crop, within: desktop.bounds,
                                                        allowsResize: true))
        let expanded = press.finish(at: click)
        content.select(expanded.rect, newSelection: expanded.newSelection)
        await #expect(throws: CancellationError.self) { _ = try await before.result() }
        let after = try #require(content.recognize())
        #expect(content.document.items == [mark])
        #expect(after.image.width == 260 && after.image.height == 140)
        // The same desktop point (150, 60) now uses the left display's 2x scale.
        #expect(try pixel(after.image, 140, 80)[0] > 225)
        #expect(try pixel(after.image, 20, 40)[0] < 10)
    }

    @Test @MainActor func moveOverlappingAnnotationsWithoutChangingOrderOrCrop() throws {
        let screen = DesktopSnapshot(displays: [try display(1, CGRect(x: 0, y: 0, width: 200, height: 120), scale: 2, level: 0)])
        let content = SelectionContent(desktop: screen)
        let crop = CGRect(x: 20, y: 32, width: 150, height: 80)
        content.select(crop)
        let box = AnnotationItem(tool: .rect, color: .red, lineWidth: 3,
                                 points: [CodablePoint(x: 32, y: 46), CodablePoint(x: 64, y: 70)])
        content.add(box)
        content.add(AnnotationItem(tool: .step, color: .blue, lineWidth: 3, points: [CodablePoint(x: 62, y: 60)]))
        let original = content.document.items
        #expect(content.annotation(at: CGPoint(x: 60, y: 60))?.stepNumber == 1)
        #expect(content.annotation(at: CGPoint(x: 140, y: 60)) == nil)
        let start = CGPoint(x: 36, y: 50)
        var drag = AnnotationDrag(try #require(content.annotation(at: start)), at: start, in: crop)
        let before = try #require(content.image())
        drag.update(to: CGPoint(x: -1000, y: 600))
        drag.update(to: CGPoint(x: 108, y: 54))
        #expect(content.document.items == original)
        #expect(content.image() === before)
        #expect(drag.preview.boundingRect == box.boundingRect.offsetBy(dx: 72, dy: 4))
        content.commit(drag)
        #expect(content.rect == crop)
        #expect(content.document.items == [drag.preview, original[1]])
        let after = try #require(content.image())
        // Global x = 32 -> 104. The crop starts at x = 20, at Retina scale.
        #expect(try pixel(before, 24, 50)[0] > 225)
        #expect(try pixel(after, 24, 50)[0] < 10)
        #expect(try pixel(after, 168, 50)[0] > 225)
        content.undo()
        #expect(content.document.items == original)
        #expect(try pixel(#require(content.image()), 24, 50)[0] > 225)
        content.redo()
        #expect(content.document.items == [drag.preview, original[1]])
        #expect(try pixel(#require(content.image()), 168, 50)[0] > 225)
    }

    @Test @MainActor func onlyCommittedMovementInvalidatesRecognitionAndRedo() async throws {
        let display = try display(1, CGRect(x: 0, y: 0, width: 150, height: 80), scale: 1, level: 0)
        let screen = DesktopSnapshot(displays: [display])
        let content = SelectionContent(desktop: screen) { image in
            OCRJob(image: image) { _ in OCRResult(lines: []) }
        }
        let start = CGPoint(x: 40, y: 35)
        content.select(screen.bounds)
        content.add(AnnotationItem(tool: .step, color: .red, lineWidth: 2, points: [CodablePoint(start)]))
        let initial = try #require(content.annotation(at: start))
        var drag = AnnotationDrag(initial, at: start, in: screen.bounds)
        drag.update(to: CGPoint(x: 90, y: 50))
        content.commit(drag)
        content.undo()
        let recognition = try #require(content.recognize())
        drag.update(to: start)
        content.commit(drag)
        #expect(content.document.canRedo)
        #expect(content.recognize() === recognition)
        drag.update(to: CGPoint(x: 75, y: 40))
        content.commit(drag)
        #expect(!content.document.canRedo)
        #expect(content.document.nextStepNumber == 2)
        await #expect(throws: CancellationError.self) { _ = try await recognition.result() }
    }

    @Test @MainActor func deletingTheLastAnnotationRestoresPixelsAndRefreshesOCR() async throws {
        let screen = DesktopSnapshot(displays: [try display(1, CGRect(x: 0, y: 0, width: 100, height: 80), scale: 2, level: 0)])
        let content = SelectionContent(desktop: screen) { image in
            OCRJob(image: image) { _ in OCRResult(lines: []) }
        }
        content.select(screen.bounds)
        let raw = try #require(content.image())
        let item = AnnotationItem(tool: .rect, color: .red, lineWidth: 4,
                                  points: [CodablePoint(x: 20, y: 30), CodablePoint(x: 60, y: 50)])
        content.add(item)
        let job = try #require(content.recognize())
        #expect(try pixel(job.image, 40, 80)[0] > 225)
        content.removeAnnotation(id: item.id)
        #expect(content.lastEditableAnnotation == nil)
        #expect(content.image() === raw)
        await #expect(throws: CancellationError.self) { _ = try await job.result() }
        content.undo()
        #expect(content.lastEditableAnnotation == item)
        #expect(try pixel(#require(content.image()), 40, 80)[0] > 225)
        content.redo()
        #expect(content.image() === raw)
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
