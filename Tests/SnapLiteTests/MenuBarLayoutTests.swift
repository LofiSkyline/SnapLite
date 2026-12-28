import CoreGraphics
import Testing
@testable import SnapLite

@Suite
struct MenuBarLayoutTests {
    private let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let visible = CGRect(x: 0, y: 60, width: 1440, height: 816)
    private let content = CGSize(width: 300, height: 508)

    @Test func followsCurrentButtonPositionAndWidth() {
        let button = CGRect(x: 960, y: 876, width: 24, height: 24)
        let wider = CGRect(x: 940, y: 876, width: 100, height: 24)
        let moved = wider.offsetBy(dx: -200, dy: 0)
        for anchor in [button, wider, moved] {
            let frame = MenuBarLayout.frame(anchor: anchor, visibleFrame: visible, contentSize: content)
            #expect(frame.midX == anchor.midX)
            #expect(frame.maxY == anchor.minY - 8)
            #expect(frame.size == content)
        }
    }

    @Test func staysInsideBothScreenEdgesAndBelowVisibleMenuBar() {
        let left = CGRect(x: 0, y: 880, width: 70, height: 20)
        let right = left.offsetBy(dx: 1370, dy: 0)
        let a = MenuBarLayout.frame(anchor: left, visibleFrame: visible, contentSize: content)
        let b = MenuBarLayout.frame(anchor: right, visibleFrame: visible, contentSize: content)
        #expect(a.minX == 8)
        #expect(b.maxX == 1432)
        #expect(a.maxY == 868 && b.maxY == 868)
    }

    @Test func respectsSideDockOnNegativeOriginDisplay() {
        let available = CGRect(x: -1848, y: -240, width: 1848, height: 1056)
        let anchor = CGRect(x: -1900, y: 816, width: 76, height: 24)
        let frame = MenuBarLayout.frame(anchor: anchor, visibleFrame: available, contentSize: content)
        #expect(frame == CGRect(x: -1840, y: 300, width: 300, height: 508))
    }

    @Test func shortScreenCapsBothDimensionsAboveDock() {
        let available = CGRect(x: 1500, y: -240, width: 280, height: 380)
        let anchor = CGRect(x: 1624, y: 116, width: 32, height: 24)
        let frame = MenuBarLayout.frame(anchor: anchor, visibleFrame: available, contentSize: content)
        #expect(frame == CGRect(x: 1508, y: -232, width: 264, height: 340))
    }

    @Test func staleButtonUsesClickedMenuBarOnStackedDisplay() throws {
        let upper = CGRect(x: 80, y: 900, width: 1360, height: 768)
        let stale = CGRect(x: 960, y: 876, width: 80, height: 24)
        let click = CGPoint(x: 1040, y: 1658)
        let anchor = try #require(MenuBarLayout.anchor(button: stale, click: click,
                                                       screens: [main, upper], menuBarHeight: 24))
        #expect(anchor.midX == click.x)
        #expect(anchor.minY == 1644 && anchor.maxY == upper.maxY)
        let frame = MenuBarLayout.frame(anchor: anchor, visibleFrame: upper, contentSize: content)
        #expect(frame.maxY == 1636)
        #expect(upper.contains(frame))
    }

    @Test func keyboardAndPointerUseLiveButtonWhenAvailable() {
        let button = CGRect(x: 1020, y: 876, width: 84, height: 24)
        let click = CGPoint(x: 1024, y: 886)
        #expect(MenuBarLayout.anchor(button: button, click: click, screens: [main], menuBarHeight: 24) == button)
        #expect(MenuBarLayout.anchor(button: button, click: nil, screens: [main], menuBarHeight: 24) == button)
        let offscreen = button.offsetBy(dx: -1800, dy: 0)
        for invalid in [CGRect.zero, .null, offscreen] {
            #expect(MenuBarLayout.anchor(button: invalid, click: nil, screens: [main], menuBarHeight: 24) == nil)
        }
    }
}
