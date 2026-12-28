import CoreGraphics
import Foundation
import Testing
@testable import SnapLite

@Suite
@MainActor
struct VisionOCRTests {
    private actor Counter {
        private(set) var calls = 0
        func run() -> OCRResult {
            calls += 1
            return OCRResult(lines: [OCRLine(text: "文字", bounds: .zero, confidence: 1)])
        }
    }

    private func image() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 32, height: 18, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage())
    }

    @Test func oneEagerRecognitionForSeveralConsumers() async throws {
        let counter = Counter()
        let started = AsyncStream<Void>.makeStream()
        let job = OCRJob(image: try image()) { _ in
            started.continuation.yield()
            return await counter.run()
        }
        var events = started.stream.makeAsyncIterator()
        _ = await events.next() // Nothing has called result() yet.
        started.continuation.finish()
        async let forEditing = job.result()
        async let forPanel = job.result()
        let (a, b) = try await (forEditing, forPanel)
        #expect(a.text == "文字")
        #expect(a == b)
        #expect(try await job.result() == a)
        #expect(await counter.calls == 1)
    }

    @Test func cancelledSelectionCannotDeliverEvenACachedResult() async throws {
        let job = OCRJob(image: try image()) { _ in OCRResult(lines: []) }
        _ = try await job.result()
        job.cancel()
        await #expect(throws: CancellationError.self) { _ = try await job.result() }
    }

    @Test func lateCallbacksFromReplacedSelectionDoNotPublish() async throws {
        let gate = AsyncStream<Void>.makeStream()
        let job = OCRJob(image: try image()) { _ in
            for await _ in gate.stream { }
            return OCRResult(lines: [OCRLine(text: "旧内容", bounds: .zero, confidence: 1)])
        }
        let waiting = Task { try await job.result() }
        job.cancel()
        gate.continuation.finish()
        await #expect(throws: CancellationError.self) { _ = try await waiting.value }
    }

    @Test func boxesUseTopLeftPixelsAndClipToImage() {
        let size = CGSize(width: 240, height: 120)
        let original = CGRect(x: 0.25, y: 0.625, width: 0.5, height: 0.25)
        #expect(OCRLine.imageBounds(original, in: size) == CGRect(x: 60, y: 15, width: 120, height: 30))
        let partial = CGRect(x: -0.25, y: 0.75, width: 0.5, height: 0.5)
        #expect(OCRLine.imageBounds(partial, in: size) == CGRect(x: 0, y: 0, width: 60, height: 30))
    }

    @Test func formattingIsReversibleAndPreservesManualEdits() {
        let source = ["中 文 空 格", "第二行。", "Some", "words.", "", "新段落"]
        let result = OCRResult(lines: source.map { OCRLine(text: $0, bounds: .zero, confidence: 1) })
        let state = OCRResultState()
        state.display(result)
        state.copied = true
        state.mergeLines = true
        #expect(!state.copied)
        #expect(state.text == "中 文 空 格第二行。\nSome words.\n\n新段落")
        state.cleanSpaces = true
        #expect(state.text == "中文空格第二行。\nSome words.\n\n新段落")
        state.mergeLines = false
        #expect(state.text == "中文空格\n第二行。\nSome\nwords.\n\n新段落")
        state.cleanSpaces = false
        #expect(state.text == result.text)
        state.mergeLines = true
        state.edit("手 工校正\n下一行")
        state.cleanSpaces = true
        #expect(state.text == "手工校正\n下一行")
        state.cleanSpaces = false
        #expect(state.text == "手 工校正\n下一行")
    }

    @Test func emptyResultNeverPresentsStaleText() {
        let state = OCRResultState()
        state.display(OCRResult(lines: [OCRLine(text: "上次结果", bounds: .zero, confidence: 1)]))
        state.display(OCRResult(lines: []))
        #expect(state.error != nil)
        #expect(state.text.isEmpty)
        #expect(!state.copied)
    }
}
