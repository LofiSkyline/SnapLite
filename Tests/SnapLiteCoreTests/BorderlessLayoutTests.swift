import CoreGraphics
import XCTest
@testable import SnapLiteCore

final class BorderlessLayoutTests: XCTestCase {
    private let canvas = CGRect(x: 0, y: 0, width: 800, height: 500)
    private let first = CGRect(x: 60, y: 60, width: 180, height: 16)

    private func groups(_ parts: SelectionEdges.Layout) -> [BorderlessGroup] {
        BorderlessGroups.detect(parts, canvas: canvas, windows: [canvas])
    }

    func testRepeatedNarrowGutterIsNotPunctuation() throws {
        var layout = SelectionEdges.Layout()
        for dy: CGFloat in [0, 24, 48] {
            layout.text.append(first.offsetBy(dx: 0, dy: dy))
            layout.text.append(first.offsetBy(dx: first.width + 12, dy: dy))
        }
        let columns = groups(layout).sorted { $0.paragraph.minX < $1.paragraph.minX }
        XCTAssertEqual(columns.map { $0.lines.count }, [3, 3])
        XCTAssertLessThan(try XCTUnwrap(columns.first).paragraph.maxX, try XCTUnwrap(columns.last).paragraph.minX)
    }

    func testRepeatedSmallIconsKeepMenuRowsSeparate() {
        var layout = SelectionEdges.Layout()
        for dy: CGFloat in [0, 22, 44, 66] {
            layout.text.append(first.offsetBy(dx: 0, dy: dy))
            layout.markers.append(CGRect(x: 32, y: 60 + dy, width: 16, height: 16))
        }
        XCTAssertTrue(groups(layout).isEmpty)
    }

    func testRuleBetweenTwoLinesBreaksParagraph() {
        var layout = SelectionEdges.Layout()
        layout.text = [first, first.offsetBy(dx: 0, dy: 24)]
        XCTAssertEqual(groups(layout).count, 1)
        layout.dividers = [CGRect(x: 50, y: 80, width: 210, height: 1)]
        XCTAssertTrue(groups(layout).isEmpty)
    }

    func testButtonNextToShortLinePreventsAccidentalGrouping() {
        var layout = SelectionEdges.Layout()
        layout.text = [first, CGRect(x: 60, y: 88, width: 75, height: 15)]
        layout.outlines = [CGRect(x: 152, y: 83, width: 80, height: 27)]
        XCTAssertTrue(groups(layout).isEmpty)
    }

    func testPanelWithTextDoesNotBecomeAPictureAttachment() throws {
        var layout = SelectionEdges.Layout()
        layout.text = [first, first.offsetBy(dx: 0, dy: 24)]
        layout.outlines = [CGRect(x: 60, y: 110, width: 190, height: 110)]
        let withArtwork = try XCTUnwrap(groups(layout).first)
        XCTAssertNotNil(withArtwork.attachment)
        layout.text.append(CGRect(x: 68, y: 122, width: 140, height: 15))
        let withCard = try XCTUnwrap(groups(layout).first)
        XCTAssertNil(withCard.block)
        XCTAssertNil(withCard.attachment)
    }

    func testGroupingSkipsExcessiveComponentCounts() {
        var layout = SelectionEdges.Layout()
        layout.text = Array(repeating: first, count: 3000)
        XCTAssertTrue(groups(layout).isEmpty)
    }
}
