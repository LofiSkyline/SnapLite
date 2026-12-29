import CoreGraphics
import Testing
@testable import SnapLite

@Suite
struct SnapHoverTests {
    private let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
    private let window = CGRect(x: 40, y: 30, width: 500, height: 400)
    private let card = CGRect(x: 80, y: 80, width: 360, height: 180)
    private let button = CGRect(x: 100, y: 100, width: 100, height: 40)
    private let point = CGPoint(x: 120, y: 110)

    @Test func windowAppearsImmediatelyAndDetailsWaitForStillness() throws {
        var hover = SnapHover()
        hover.update(at: point, choices: [window, screen], window: window, now: 0)
        #expect(hover.rect == window)
        let choices = [button, card, window, screen]
        hover.update(at: point, choices: choices, window: window, now: 0.01)
        let first = try #require(hover.deadline)
        hover.update(at: CGPoint(x: 175, y: 110), choices: choices, window: window, now: 0.03)
        let second = try #require(hover.deadline)
        #expect(second > first)
        hover.settle(at: first)
        #expect(hover.rect == window)
        hover.settle(at: second)
        #expect(hover.rect == button)
        #expect(hover.deadline == nil)
    }

    @Test func onePointOfJitterDoesNotFlashTheParent() {
        var hover = SnapHover()
        let choices = [button, card, window, screen]
        let edge = CGPoint(x: 120, y: 100)
        hover.update(at: edge, choices: choices, window: window, now: 0)
        hover.settle(at: 1)
        hover.update(at: CGPoint(x: 120, y: 99), choices: [card, window, screen], window: window, now: 1.01)
        #expect(hover.rect == button)
        hover.update(at: edge, choices: choices, window: window, now: 1.02)
        hover.settle(at: 2)
        #expect(hover.rect == button)
    }

    @Test func movingBetweenSiblingsShowsOnlyTheirParentUntilSettled() {
        var hover = SnapHover()
        hover.update(at: point, choices: [button, card, window, screen], window: window, now: 0)
        hover.settle(at: 1)
        for i in 1...2 {
            let sibling = button.offsetBy(dx: CGFloat(i * 110), dy: 0)
            hover.update(at: CGPoint(x: sibling.midX, y: sibling.midY),
                         choices: [sibling, card, window, screen], window: window, now: 1 + Double(i) * 0.01)
            #expect(hover.rect == card)
        }
        hover.settle(at: 2)
        #expect(hover.rect == button.offsetBy(dx: 220, dy: 0))
    }

    @Test func wheelDoesNotSkipParentWhilePointerIsJustOutsideAControl() {
        var hover = SnapHover()
        hover.update(at: point, choices: [button, card, window, screen], window: window, now: 0)
        hover.settle(at: 1)
        hover.update(at: CGPoint(x: 120, y: 99), choices: [card, window, screen], window: window, now: 1.1)
        #expect(hover.rect == button)
        hover.step(outward: true, wrap: false)
        #expect(hover.rect == card)
    }

    @Test func crossingATouchingSiblingInTwoStepsStillWaitsForThePointer() {
        var hover = SnapHover()
        let neighbor = button.offsetBy(dx: button.width, dy: 0)
        hover.update(at: point, choices: [button, card, window, screen], window: window, now: 0)
        hover.settle(at: 1)
        let choices = [neighbor, card, window, screen]
        hover.update(at: CGPoint(x: 201, y: 110), choices: choices, window: window, now: 1.01)
        #expect(hover.rect == button)
        hover.update(at: CGPoint(x: 206, y: 110), choices: choices, window: window, now: 1.02)
        #expect(hover.rect == card)
        hover.settle(at: 2)
        #expect(hover.rect == neighbor)
    }

    @Test func leavingAWindowOrSuppressingSnapDropsStaleHighlights() {
        var hover = SnapHover()
        let next = CGRect(x: 540, y: 40, width: 220, height: 300)
        hover.update(at: CGPoint(x: 539, y: 110), choices: [window, screen], window: window, now: 0)
        hover.step(outward: true, wrap: false)
        #expect(hover.rect == screen)
        let child = CGRect(x: 540, y: 100, width: 60, height: 20)
        hover.update(at: CGPoint(x: 540, y: 110), choices: [child, next, screen], window: next, now: 0.01)
        #expect(hover.rect == next)
        hover.update(at: point, choices: [], window: nil, now: 0.02)
        hover.settle(at: 1)
        #expect(hover.rect == nil)
        #expect(hover.deadline == nil)
    }

    @Test func explicitChoiceSurvivesLateResultsAndWheelStopsAtTheEnds() {
        for wrap in [false, true] {
            var hover = SnapHover()
            hover.update(at: point, choices: [card, window, screen], window: window, now: 0)
            hover.step(outward: false, wrap: wrap)
            #expect(hover.rect == card)
            hover.update(at: point, choices: [button, card, window, screen], window: window, now: 0.02)
            hover.settle(at: 1)
            #expect(hover.rect == card)
            hover.step(outward: false, wrap: wrap)
            #expect(hover.rect == button)
            hover.step(outward: false, wrap: wrap)
            #expect(hover.rect == (wrap ? screen : button))
        }
    }

    @Test func paragraphIsAutomaticWhileLineAndMessageRemainReachable() {
        let first = CGRect(x: 100, y: 100, width: 260, height: 16)
        let second = CGRect(x: 100, y: 124, width: 155, height: 16)
        let paragraph = first.union(second)
        for wrap in [false, true] {
            var hover = SnapHover()
            hover.update(at: point, choices: [first, paragraph, card, window, screen],
                         window: window, now: 0, preferred: paragraph)
            #expect(hover.rect == window)
            hover.settle(at: 1)
            #expect(hover.rect == paragraph)
            hover.update(at: CGPoint(x: 120, y: 132), choices: [second, paragraph, card, window, screen],
                         window: window, now: 1.1, preferred: paragraph)
            #expect(hover.rect == paragraph)
            #expect(hover.deadline == nil)
            hover.step(outward: false, wrap: wrap)
            #expect(hover.rect == second)
            hover.step(outward: true, wrap: wrap)
            #expect(hover.rect == paragraph)
            hover.step(outward: true, wrap: wrap)
            #expect(hover.rect == card)
            hover.step(outward: true, wrap: wrap)
            #expect(hover.rect == window)
        }
    }

    @Test func lateParagraphReplacesPendingLineButNotAManualChoice() throws {
        let line = CGRect(x: 100, y: 100, width: 260, height: 16)
        let paragraph = CGRect(x: 100, y: 100, width: 270, height: 65)
        var automatic = SnapHover()
        automatic.update(at: point, choices: [line, window, screen], window: window, now: 0)
        let firstDeadline = try #require(automatic.deadline)
        var pinned = automatic
        pinned.step(outward: false, wrap: false)
        let complete = [line, paragraph, card, window, screen]
        automatic.update(at: point, choices: complete, window: window, now: 0.02, preferred: paragraph)
        pinned.update(at: point, choices: complete, window: window, now: 0.02, preferred: paragraph)
        automatic.settle(at: firstDeadline)
        #expect(automatic.rect == window)
        automatic.settle(at: 1)
        pinned.settle(at: 1)
        #expect(automatic.rect == paragraph)
        #expect(pinned.rect == line)
        pinned.step(outward: true, wrap: false)
        #expect(pinned.rect == paragraph)
    }

    @Test func scrollRequiresVerticalIntentAndResetsOnReversalOrPause() {
        var scroll = SnapScroll()
        func step(_ dy: CGFloat, at time: Double, dx: CGFloat = 0, precise: Bool = true) -> Bool? {
            scroll.step(dx: dx, dy: dy, precise: precise, now: time)
        }
        #expect(step(20, at: 0, dx: 25) == nil)
        #expect(step(12, at: 0.01) == nil)
        #expect(step(-6, at: 0.02) == nil)
        #expect(step(-10, at: 0.03) == false)
        #expect(step(12, at: 0.04) == nil)
        #expect(step(4, at: 1) == nil)
        #expect(step(12, at: 1.01) == true)
        #expect(step(-1, at: 2, precise: false) == false)
    }
}
