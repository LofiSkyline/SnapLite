import CoreGraphics
import Foundation
import SnapLiteCore
import Testing
@testable import SnapLite

@Suite
struct AnnotationInteractionTests {
    private let crop = CGRect(x: 80, y: 80, width: 500, height: 320)
    private let box = AnnotationItem(tool: .rect, color: .red, lineWidth: 3,
                                     points: [.init(x: 160, y: 150), .init(x: 280, y: 220)])
    private let center = CGPoint(x: 220, y: 185)

    @Test func hoverDoesNotArmDeletionAndPressNeedsNoPreviousMouseMove() throws {
        var interaction = AnnotationInteraction()
        let target = interaction.target(at: center, in: crop, items: [box])
        let hit = try #require(target)
        #expect(hit.handle == .move)
        #expect(interaction.selectedID == nil)
        #expect(interaction.hoveredID == box.id)
        interaction.select(hit.item)
        #expect(interaction.selectedID == box.id && interaction.hoveredID == nil)
        var drag = AnnotationDrag(hit.item, at: center, in: crop, handle: hit.handle)
        drag.update(to: .init(x: 230, y: 195))
        #expect(drag.preview.points.first == .init(x: 170, y: 160))
        interaction.reconcile(items: [], in: crop)
        #expect(interaction.selectedID == nil)
    }

    @Test func hoverSurvivesTheGapToTheRotationKnobAndCorners() throws {
        let line = AnnotationItem(tool: .arrow, color: .blue, lineWidth: 3,
                                  points: [.init(x: 160, y: 160), .init(x: 310, y: 290)])
        let controls = try #require(AnnotationControls(line, in: crop))
        var interaction = AnnotationInteraction()
        func hit(_ p: CGPoint) -> AnnotationHandle? {
            interaction.target(at: p, in: crop, items: [line])?.handle
        }
        #expect(hit(.init(x: 235, y: 225)) == .move)
        #expect(hit(.init(x: 240, y: 185)) == nil)
        #expect(interaction.hoveredID == line.id)
        #expect(hit(.init(x: controls.stem.x, y: controls.stem.y - 12)) == nil)
        #expect(hit(controls.knob) == .rotate)
        for corner in AnnotationCorner.allCases {
            #expect(hit(controls.corners[corner.rawValue]) == .scale(corner))
        }
        #expect(hit(.init(x: 520, y: 300)) == nil)
        #expect(interaction.hoveredID == nil && interaction.selectedID == nil)
        #expect(hit(controls.knob) == nil)
    }

    @Test func topLayerWinsButHoverCannotRetargetDeletion() throws {
        let badge = AnnotationItem(tool: .step, color: .red, lineWidth: 2, points: [.init(center)])
        var interaction = AnnotationInteraction()
        interaction.select(box)
        let top = interaction.target(at: center, in: crop, items: [box, badge])
        #expect(top?.item.id == badge.id)
        #expect(interaction.selectedID == box.id)
        #expect(interaction.target(at: center, in: crop, items: [box, badge], bypass: true) == nil)
        #expect(interaction.hoveredID == nil)
        interaction.reconcile(items: [badge], in: crop)
        #expect(interaction.selectedID == nil)
    }

    @Test func visibleGripsOutsideCropTakePriorityOverRedrawing() throws {
        let edge = AnnotationItem(tool: .ellipse, color: .red, lineWidth: 3,
                                  points: [.init(x: 81, y: 81), .init(x: 189, y: 140)])
        let grip = try #require(AnnotationControls(edge, in: crop)).corners[0]
        #expect(!crop.contains(grip))
        var interaction = AnnotationInteraction()
        let body = interaction.target(at: .init(x: 130, y: 105), in: crop, items: [edge])
        #expect(body?.handle == .move)
        #expect(interaction.target(at: grip, in: crop, items: [edge])?.handle == .scale(.topLeft))
        #expect(interaction.target(at: .init(x: 0, y: 0), in: crop, items: [edge]) == nil)
    }
}
