import CoreGraphics
import Foundation
import Testing
@testable import SnapLite

@Suite
struct WindowOrderTests {
    private let front = CGRect(x: 20, y: 40, width: 450, height: 320)
    private let back = CGRect(x: 320, y: 90, width: 220, height: 180)

    private func entry(_ id: CGWindowID, alpha: Double = 1) -> NSDictionary {
        [kCGWindowNumber as String: NSNumber(value: id), kCGWindowAlpha as String: NSNumber(value: alpha)]
    }

    @Test func usesQuartzOrderRegardlessOfWindowSizeOrShareableContentOrder() {
        let windows: [WindowOrder.Window] = [(2, back), (1, front)]
        let frames = WindowOrder.frames(windows, orderedBy: [entry(1), entry(2)])
        #expect(frames == [front, back])
        #expect(frames.first { $0.contains(CGPoint(x: 372, y: 150)) } == front)
        #expect(frames.first { $0.contains(CGPoint(x: 500, y: 150)) } == back)
    }

    @Test func skipsUnknownInvisibleMissingAndDuplicateWindows() {
        let windows: [WindowOrder.Window] = [(1, front), (2, back), (3, .zero)]
        let order = [entry(99), entry(1, alpha: 0), NSDictionary(), entry(2), entry(2)]
        #expect(WindowOrder.frames(windows, orderedBy: order) == [back])
    }

    @Test func unavailableOrderStillAllowsImmediateWindowSelection() {
        let windows: [WindowOrder.Window] = [(2, back), (1, front)]
        #expect(WindowOrder.frames(windows, orderedBy: nil) == [back, front])
        #expect(WindowOrder.frames(windows, orderedBy: []) == [back, front])
    }

    @Test func clippingOnDisplayAboveLeftPreservesOrderAndFiltersThinSlivers() {
        let screen = CGRect(x: -600, y: 800, width: 600, height: 400)
        let spanning = CGRect(x: -80, y: -120, width: 350, height: 280)
        let thin = CGRect(x: -23, y: -180, width: 400, height: 100)
        let behind = CGRect(x: -200, y: -190, width: 190, height: 180)
        let result = WindowOrder.localFrames([spanning, thin, behind], on: screen, primaryTop: 800)
        #expect(result == [CGRect(x: 520, y: 280, width: 80, height: 120),
                           CGRect(x: 400, y: 210, width: 190, height: 180)])
    }
}
