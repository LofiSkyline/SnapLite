import AppKit
import SnapLiteCore
import SwiftUI
import Testing
@testable import SnapLite

@MainActor
@Suite
struct MenuBarContentTests {
    @Test func wideAndTallThumbnailsStayInTheirCards() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let coordinator = AppCoordinator()
        let view = MenuBarPopoverView(coordinator: coordinator, hotKeys: .shared, onClose: {}, onSettings: {})
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        let emptyHeight = MenuBarLayout.measure(host, availableWidth: 1440).height

        for (index, size) in [(2000, 80), (80, 2000), (800, 800)].enumerated() {
            let url = folder.appendingPathComponent("\(index).png")
            let image = try bitmap(size.0, size.1)
            image.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            image.fill(CGRect(x: 0, y: 0, width: size.0, height: size.1))
            let png = try #require(image.makeImage())
            #expect(AppCoordinator.writePNG(png, to: url))
            coordinator.appendHistory(CaptureRecord(title: "Preview", kind: .screenshot, byteSize: 2000, fileURL: url))
        }

        let size = MenuBarLayout.measure(host, availableWidth: 1440)
        #expect(size.height > emptyHeight)
        #expect(size.width == MenuBarLayout.preferredWidth)
        let image = try #require(ImageRenderer(content: view).cgImage)
        let canvas = try bitmap(image.width, image.height)
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        // Three distinct spans of red pixels, surrounded by the menu padding.
        let spans = try withExtendedLifetime(canvas) {
            let bytes = try #require(canvas.data).assumingMemoryBound(to: UInt8.self)
            var rows: [[Range<Int>]] = []
            for y in 0..<image.height {
                var ranges: [Range<Int>] = []
                var start: Int?
                for x in 0...image.width {
                    let i = y * canvas.bytesPerRow + x * 4
                    if x < image.width && bytes[i] > 230 && bytes[i + 1] < 15 && bytes[i + 2] < 15 {
                        if start == nil { start = x }
                    } else if let first = start {
                        ranges.append(first..<x)
                        start = nil
                    }
                }
                if !ranges.isEmpty { rows.append(ranges) }
            }
            return rows
        }
        #expect(!spans.isEmpty)
        #expect(spans.allSatisfy { $0.count == 3 && $0[0].lowerBound > 0 && $0[2].upperBound < image.width })
        let shortSize = host.sizeThatFits(in: CGSize(width: 264, height: 320))
        #expect(shortSize.width <= 264 && shortSize.height <= 320)
    }

    private func bitmap(_ w: Int, _ h: Int) throws -> CGContext {
        try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }
}
