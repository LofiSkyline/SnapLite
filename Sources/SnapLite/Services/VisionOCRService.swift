import CoreGraphics
import CoreText
import Foundation
import Vision

struct OCRLine: Sendable, Equatable {
    let text: String
    /// Image pixels, measured down from the upper-left of the crop.
    let bounds: CGRect
    let confidence: Float

    static func imageBounds(_ box: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
               width: box.width * size.width, height: box.height * size.height)
            .intersection(CGRect(origin: .zero, size: size))
    }
}

struct OCRResult: Sendable, Equatable {
    let text: String
    let lines: [OCRLine]
    let durationMs: Int

    init(lines: [OCRLine], durationMs: Int = 0) {
        self.lines = lines
        self.text = lines.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        self.durationMs = durationMs
    }
}

/// A job belongs to one version of one selection. Its task starts immediately;
/// automatic detection, character editing and the OCR window all await the same result.
@MainActor
final class OCRJob {
    let image: CGImage
    private var task: Task<OCRResult, Error>?

    init(image: CGImage, recognize: @escaping @Sendable (CGImage) async throws -> OCRResult = VisionOCRService.recognize) {
        self.image = image
        task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try await recognize(image)
        }
    }

    func result() async throws -> OCRResult {
        try Task.checkCancellation()
        guard let task else { throw CancellationError() }
        let output = try await task.value
        try Task.checkCancellation()
        guard self.task != nil else { throw CancellationError() }
        return output
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }
}

/// Serial Vision execution bounds memory and keeps model startup off the UI thread.
enum VisionOCRService {
    private static let worker = Worker()

    @discardableResult
    static func prewarm() -> Task<Void, Never> {
        Task.detached(priority: .utility) { await worker.prepareIfNeeded() }
    }

    // Vision's mutable VNRequest is not Sendable. Each pass is configured
    // once, then used by one worker. Its only concurrent operation is cancel().
    private final class Pass: @unchecked Sendable {
        private let request = VNRecognizeTextRequest()

        init() {
            // The fast path does not support Chinese on all target systems.
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        }

        func cancel() { request.cancel() }

        func perform(on image: CGImage) throws -> [OCRLine] {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            try Task.checkCancellation()
            let size = CGSize(width: image.width, height: image.height)
            return (request.results ?? []).compactMap { observation in
                guard let match = observation.topCandidates(1).first, !match.string.isEmpty else { return nil }
                return OCRLine(text: match.string,
                               bounds: OCRLine.imageBounds(observation.boundingBox, in: size),
                               confidence: match.confidence)
            }
        }
    }

    static func recognize(_ image: CGImage) async throws -> OCRResult {
        let start = DispatchTime.now().uptimeNanoseconds
        let request = Pass()
        return try await withTaskCancellationHandler {
            let lines = try await worker.run(request, image: image)
            try Task.checkCancellation()
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            return OCRResult(lines: lines, durationMs: Int(elapsed / 1_000_000))
        } onCancel: {
            request.cancel()
        }
    }

    private actor Worker {
        private var started = false

        func prepareIfNeeded() {
            guard !started else { return }
            autoreleasepool {
                // Non-empty synthetic text exercises recognition as well as detection.
                // No screen access, pasteboard changes or history entries at startup.
                guard let context = CGContext(
                    data: nil, width: 360, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return }
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: 360, height: 80))
                context.setFillColor(gray: 0, alpha: 1)
                context.textPosition = CGPoint(x: 24, y: 26)
                let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 26, nil)
                let text = NSAttributedString(string: "文字识别 OCR 123", attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font
                ])
                CTLineDraw(CTLineCreateWithAttributedString(text), context)
                guard let image = context.makeImage() else { return }
                _ = try? run(Pass(), image: image)
            }
        }

        func run(_ request: Pass, image: CGImage) throws -> [OCRLine] {
            try Task.checkCancellation()
            started = true
            return try autoreleasepool { try request.perform(on: image) }
        }
    }
}
