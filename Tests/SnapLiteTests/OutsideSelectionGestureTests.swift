import CoreGraphics
import SnapLiteCore
import Testing
@testable import SnapLite

@Suite
struct OutsideSelectionGestureTests {
    private let desktop = CGRect(x: 0, y: 0, width: 400, height: 300)
    private let crop = CGRect(x: 100, y: 80, width: 120, height: 90)

    private func press(_ point: CGPoint, resize: Bool = true) throws -> OutsideSelectionGesture {
        try #require(OutsideSelectionGesture(at: point, selection: crop, within: desktop, allowsResize: resize))
    }

    @Test func interiorAndExactEdgesStayWithExistingTools() {
        for x in [crop.minX, crop.midX, crop.maxX] {
            for y in [crop.minY, crop.midY, crop.maxY] {
                let gesture = OutsideSelectionGesture(at: CGPoint(x: x, y: y), selection: crop,
                                                      within: desktop, allowsResize: true)
                #expect(gesture == nil)
            }
        }
    }

    @Test func clicksExtendOnlyTheNecessaryEdgesAndRoundOutward() throws {
        let cases: [(CGPoint, CGRect)] = [
            (CGPoint(x: 75, y: 100), CGRect(x: 75, y: 80, width: 145, height: 90)),
            (CGPoint(x: 240, y: 100), CGRect(x: 100, y: 80, width: 140, height: 90)),
            (CGPoint(x: 150, y: 50), CGRect(x: 100, y: 50, width: 120, height: 120)),
            (CGPoint(x: 150, y: 180), CGRect(x: 100, y: 80, width: 120, height: 100)),
            (CGPoint(x: 90.5, y: 60.5), CGRect(x: 90, y: 60, width: 130, height: 110)),
            (CGPoint(x: 245.5, y: 185.5), CGRect(x: 100, y: 80, width: 146, height: 106)),
            (CGPoint(x: 401, y: -1), CGRect(x: 100, y: 0, width: 300, height: 170))
        ]
        for (point, expected) in cases {
            var gesture = try press(point)
            let result = gesture.finish(at: point)
            #expect(result.rect == expected)
            #expect(!result.newSelection)
        }
    }

    @Test func smallPointerJitterExtendsToTheMouseDownPoint() throws {
        var gesture = try press(CGPoint(x: 260, y: 100), resize: false)
        gesture.update(to: CGPoint(x: 263.9, y: 100))
        #expect(gesture.preview == nil)
        let result = gesture.finish(at: CGPoint(x: 258, y: 103))
        #expect(result.rect == CGRect(x: 100, y: 80, width: 160, height: 90))
        #expect(!result.newSelection)
    }

    @Test func nearEdgeClickExtendsButDragResizesUnlessHandlesAreHidden() throws {
        let start = CGPoint(x: 224, y: 120)
        let end = CGPoint(x: 244, y: 140)
        var click = try press(start)
        let expanded = click.finish(at: start)
        #expect(expanded.rect.maxX == 224)
        var resize = try press(start)
        let adjusted = resize.finish(at: end)
        #expect(adjusted.rect == CGRect(x: 100, y: 80, width: 140, height: 90))
        #expect(!adjusted.newSelection)
        var hand = try press(start, resize: false)
        let replacement = hand.finish(at: end)
        #expect(replacement.rect == CGRect(x: 224, y: 120, width: 20, height: 20))
        #expect(replacement.newSelection)
    }

    @Test func mouseUpAloneCanCompleteAReverseDragOrMinimumSizeCrop() throws {
        let start = CGPoint(x: 300, y: 240)
        var reverse = try press(start)
        let result = reverse.finish(at: CGPoint(x: 180, y: 100))
        #expect(result.rect == CGRect(x: 180, y: 100, width: 120, height: 140))
        #expect(result.newSelection)
        var minimum = try press(start)
        let clipped = minimum.finish(at: CGPoint(x: 310, y: 320))
        #expect(clipped.rect == CGRect(x: 300, y: 240, width: 10, height: 60))
        #expect(clipped.newSelection)
    }

    @Test func dragThatReturnsOrEndsTooNarrowNeverBecomesAClick() throws {
        let start = CGPoint(x: 300, y: 240)
        for end in [start, CGPoint(x: 302, y: 241), CGPoint(x: 309, y: 260)] {
            var gesture = try press(start)
            gesture.update(to: CGPoint(x: 304, y: 240))
            #expect(gesture.preview != nil)
            gesture.update(to: CGPoint(x: 350, y: 260))
            #expect(gesture.preview == CGRect(x: 300, y: 240, width: 50, height: 20))
            let result = gesture.finish(at: end)
            #expect(result.rect == crop)
            #expect(!result.newSelection)
        }
    }

    @Test @MainActor func repeatedExtensionsKeepAnnotationHistoryUntilAValidRedraw() throws {
        let content = SelectionContent(desktop: DesktopSnapshot(displays: []))
        content.select(crop)
        let box = AnnotationItem(tool: .rect, color: .red, lineWidth: 2,
                                 points: [CodablePoint(x: 120, y: 100), CodablePoint(x: 160, y: 140)])
        content.add(box)
        content.removeAnnotation(id: box.id)
        content.undo()
        let history = content.document
        for point in [CGPoint(x: 80, y: 110), CGPoint(x: 240, y: 200)] {
            let rect = try #require(content.rect)
            var gesture = try #require(OutsideSelectionGesture(at: point, selection: rect,
                                                               within: desktop, allowsResize: false))
            let result = gesture.finish(at: point)
            content.select(result.rect, newSelection: result.newSelection)
            #expect(content.document == history)
        }
        #expect(content.rect == CGRect(x: 80, y: 80, width: 160, height: 120))
        let rect = try #require(content.rect)
        var redraw = try #require(OutsideSelectionGesture(at: CGPoint(x: 300, y: 240), selection: rect,
                                                          within: desktop, allowsResize: true))
        let result = redraw.finish(at: CGPoint(x: 350, y: 270))
        content.select(result.rect, newSelection: result.newSelection)
        #expect(content.document == AnnotationDocument())
    }
}
