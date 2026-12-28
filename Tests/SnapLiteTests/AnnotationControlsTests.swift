import CoreGraphics
import Foundation
import SnapLiteCore
import Testing
@testable import SnapLite

@Suite
struct AnnotationControlsTests {
    private let selection = CGRect(x: 100, y: 100, width: 400, height: 300)
    private let box = AnnotationItem(tool: .rect, color: .red, lineWidth: 4,
                                     points: [CodablePoint(x: 260, y: 230), CodablePoint(x: 340, y: 270)])

    @Test func eachCornerResizesAroundItsRotatedOpposite() throws {
        var item = box
        item.rotation = .pi / 6
        item.scale = 1.25
        let frame = try #require(AnnotationControls(item, in: selection))
        for corner in AnnotationCorner.allCases {
            let handle = frame.corners[corner.rawValue]
            #expect(frame.hitTest(handle) == .scale(corner))
            let grip = corner.point(in: item.untransformedBounds).applying(item.drawingTransform)
            let offset = CGPoint(x: grip.x - selection.midX, y: grip.y - selection.midY)
            let opposite = CGPoint(x: selection.midX - offset.x, y: selection.midY - offset.y)
            var drag = AnnotationDrag(item, at: handle, in: selection, handle: .scale(corner))
            drag.update(to: CGPoint(x: handle.x + offset.x, y: handle.y + offset.y))
            let resized = drag.preview
            #expect(abs(resized.scale - item.scale * 1.5) < 0.0001)
            #expect(resized.rotation == item.rotation)
            let fixed = AnnotationCorner.allCases[(corner.rawValue + 2) % 4]
                .point(in: resized.untransformedBounds).applying(resized.drawingTransform)
            #expect(hypot(fixed.x - opposite.x, fixed.y - opposite.y) < 0.0001)
        }
    }

    @Test func enlargementStopsAtCropEdgeAndCanBeReversed() throws {
        let frame = try #require(AnnotationControls(box, in: selection))
        let start = frame.corners[AnnotationCorner.bottomRight.rawValue]
        var drag = AnnotationDrag(box, at: start, in: selection, handle: .scale(.bottomRight))
        drag.update(to: CGPoint(x: 4000, y: 4000))
        let enlarged = drag.preview.visualBounds
        #expect(abs(enlarged.maxX - selection.maxX) < 0.0001)
        #expect(enlarged.maxY <= selection.maxY)
        #expect(abs(enlarged.minX - box.visualBounds.minX) < 0.0001)
        drag.update(to: start)
        #expect(drag.preview == box)
    }

    @Test func rotationSnapsTheAbsoluteAngleAndReturnsToStart() throws {
        var item = box
        item.rotation = .pi / 18
        let frame = try #require(AnnotationControls(item, in: selection))
        let angle = CGFloat.pi * 27 / 180
        let target = CGPoint(x: selection.midX + 60 * sin(angle), y: selection.midY - 60 * cos(angle))
        var drag = AnnotationDrag(item, at: frame.knob, in: selection, handle: .rotate)
        drag.update(to: target)
        #expect(abs(drag.preview.rotation - angle) < 0.0001)
        drag.update(to: target, snap: true)
        #expect(abs(drag.preview.rotation - .pi / 6) < 0.0001)
        #expect(drag.preview.points == item.points)
        drag.update(to: frame.knob, snap: true)
        #expect(drag.preview == item)
    }

    @Test func tinyRotatedItemsKeepDistinctHandlesAndAFreeCenter() throws {
        var item = box
        item.scale = 0.08
        item.rotation = .pi / 2
        let frame = try #require(AnnotationControls(item, in: selection))
        #expect(frame.knob.x > frame.stem.x)
        #expect(abs(frame.knob.x - frame.stem.x - 25) < 0.0001)
        #expect(frame.hitTest(CGPoint(x: frame.knob.x + 9, y: frame.knob.y)) == .rotate)
        #expect(frame.hitTest(CGPoint(x: selection.midX, y: selection.midY)) == nil)
        for corner in AnnotationCorner.allCases {
            #expect(frame.hitTest(frame.corners[corner.rawValue]) == .scale(corner))
        }
    }

    @Test func rotationHandleStaysReachableForAFullHeightAnnotation() throws {
        var item = box
        item.points = [CodablePoint(x: 106, y: 106), CodablePoint(x: 494, y: 394)]
        let controls = try #require(AnnotationControls(item, in: selection))
        #expect(selection.insetBy(dx: 10, dy: 10).contains(controls.knob))
        #expect(controls.hitTest(controls.knob) == .rotate)
        var drag = AnnotationDrag(item, at: controls.knob, in: selection, handle: .rotate)
        drag.update(to: CGPoint(x: 350, y: 180))
        let live = try #require(AnnotationControls(drag.preview, in: selection, rotationSide: drag.rotationSide))
        #expect(live.side == controls.side)
    }

    @Test @MainActor func onlyVisibleEditableItemsEnableTheHandAcrossHistory() throws {
        let content = SelectionContent(desktop: DesktopSnapshot(displays: []))
        content.select(selection)
        #expect(content.lastEditableAnnotation == nil)
        var glyph = box
        glyph.tool = .replaceCharacter
        content.add(glyph)
        #expect(content.lastEditableAnnotation == nil)
        let item = AnnotationItem(tool: .step, color: .red, lineWidth: 2, points: [CodablePoint(x: 160, y: 180)])
        content.add(item)
        let badge = try #require(content.lastEditableAnnotation)
        let knob = try #require(AnnotationControls(badge, in: selection)).knob
        var drag = AnnotationDrag(badge, at: knob, in: selection, handle: .rotate)
        drag.update(to: CGPoint(x: 220, y: 180))
        content.commit(drag)
        #expect(content.lastEditableAnnotation == drag.preview)
        content.undo()
        #expect(content.lastEditableAnnotation == badge)
        content.undo()
        #expect(content.lastEditableAnnotation == nil)
        content.redo()
        content.redo()
        #expect(content.lastEditableAnnotation == drag.preview)
        content.select(CGRect(x: 250, y: 200, width: 120, height: 120))
        #expect(content.lastEditableAnnotation == nil)
    }

    @Test @MainActor func deletionRestoresTheExactItemAndLayerWithoutRenumbering() throws {
        let content = SelectionContent(desktop: DesktopSnapshot(displays: []))
        content.select(selection)
        let badge = AnnotationItem(tool: .step, color: .blue, lineWidth: 3,
                                   points: [CodablePoint(x: 155, y: 170)], scale: 1.6, rotation: .pi / 3)
        content.add(box)
        content.add(badge)
        content.add(AnnotationItem(tool: .step, color: .red, lineWidth: 2,
                                   points: [CodablePoint(x: 155, y: 170)]))
        let original = content.document.items
        content.removeAnnotation(id: badge.id)
        #expect(content.document.items == [box, original[2]])
        #expect(content.lastEditableAnnotation?.stepNumber == 2)
        #expect(content.rect == selection)
        content.undo()
        #expect(content.document.items == original)
        content.removeAnnotation(id: UUID())
        #expect(content.document.canRedo)
        content.redo()
        #expect(content.document.items == [box, original[2]])
        content.undo()
        content.removeAnnotation(id: box.id)
        #expect(!content.document.canRedo)
    }
}
