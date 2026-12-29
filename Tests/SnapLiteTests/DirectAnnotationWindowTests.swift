import AppKit
import Testing
@testable import SnapLite

/// Opt-in AppKit smoke test. Exercise only a test-owned canvas containing a
/// synthetic white page. No global input, screen reads or clipboard writes.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SNAPLITE_TEST_CANVAS"] == "1"))
struct DirectAnnotationWindowTests {
    @Test func directDragScaleDeleteAndDrawAgain() throws {
        let app = NSApplication.shared
        let frame = CGRect(x: 40, y: 60, width: 960, height: 660)
        let page = try #require(CGContext(data: nil, width: 960, height: 660, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        page.setFillColor(gray: 1, alpha: 1)
        page.fill(CGRect(origin: .zero, size: frame.size))
        let screen = DisplaySnapshot(image: try #require(page.makeImage()), screenFrame: frame,
                                     backingScaleFactor: 1, displayID: 0)
        let coordinator = AppCoordinator()
        let overlay = CaptureOverlayWindowController(desktop: DesktopSnapshot(displays: [screen]),
                                                      initialMode: .standard, coordinator: coordinator)
        overlay.show()
        defer { overlay.close() }
        let window = try #require(app.windows.first { $0.level == .screenSaver && $0.frame.size == frame.size })
        let canvas = try #require(window.contentView)
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: .init(x: x, y: frame.height - y),
                modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            case .leftMouseUp: canvas.mouseUp(with: event)
            default: canvas.mouseMoved(with: event)
            }
        }
        func drag(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) throws {
            try mouse(.mouseMoved, x, y)
            try mouse(.leftMouseDown, x, y)
            try mouse(.leftMouseDragged, endX, endY)
            try mouse(.leftMouseUp, endX, endY)
        }
        func key(_ code: UInt16, _ label: String) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: label,
                charactersIgnoringModifiers: label, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
        func red(_ x: Int, _ y: Int) throws -> Bool {
            let patch = CGRect(x: x-2, y: y-2, width: 4, height: 4)
            let rep = try #require(canvas.bitmapImageRepForCachingDisplay(in: patch))
            canvas.cacheDisplay(in: patch, to: rep)
            let color = try #require(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            return color.redComponent > 0.7 && color.greenComponent < 0.55 && color.blueComponent < 0.55
        }
        try drag(70, 70, 850, 490)
        try key(15, "r")
        try drag(140, 160, 300, 260)
        try mouse(.mouseMoved, 220, 210)
        try key(51, "\u{7f}")
        #expect(try red(140, 200))
        try drag(220, 210, 280, 240)
        #expect(try !red(140, 200))
        #expect(try red(200, 240))
        try drag(366.5, 296.5, 430, 338)
        #expect(try !red(360, 240))
        #expect(try red(200, 240))
        try key(51, "\u{7f}")
        #expect(try !red(200, 240))
        try drag(520, 210, 670, 315)
        #expect(try red(520, 245))
        try key(49, " ")
        try drag(585, 245, 585, 245)
        try key(117, "\u{f728}")
        #expect(try !red(520, 245))
    }
}
