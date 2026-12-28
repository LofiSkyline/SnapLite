import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// One source per selection. Only immutable, independently owned pixels leave the sample queue.
@MainActor
final class ScrollFrameSource {
    private let displayID: CGDirectDisplayID
    private let sourceRect: CGRect
    private let scale: CGFloat
    private var output: ScrollFrameOutput?
    private var stream: SCStream?
    private var startup: Task<Void, Error>?
    private var shutdown: Task<Void, Never>?

    init(displayID: CGDirectDisplayID, sourceRect: CGRect, scale: CGFloat) {
        self.displayID = displayID
        self.sourceRect = sourceRect
        self.scale = scale
    }

    func start() async throws -> AsyncThrowingStream<CGImage, Error> {
        guard output == nil, shutdown == nil else { throw CancellationError() }
        try Task.checkCancellation()
        let (frames, continuation) = AsyncThrowingStream<CGImage, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(2)
        )
        let output = ScrollFrameOutput(continuation)
        self.output = output
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in await self?.stop() }
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            guard shutdown == nil else { throw CancellationError() }
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw ScreenCaptureError.displayNotFound
            }

            let ownPID = ProcessInfo.processInfo.processIdentifier
            let filter = SCContentFilter(
                display: display,
                excludingApplications: content.applications.filter { $0.processID == ownPID },
                exceptingWindows: []
            )
            let config = SCStreamConfiguration()
            config.sourceRect = sourceRect
            config.width = Int((sourceRect.width * scale).rounded())
            config.height = Int((sourceRect.height * scale).rounded())
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.showsCursor = false
            config.minimumFrameInterval = CMTime(value: 1, timescale: 24)
            config.queueDepth = 3

            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            self.stream = stream
            let startup = Task { try await stream.startCapture() }
            self.startup = startup
            try await startup.value
            try Task.checkCancellation()
            guard shutdown == nil else { throw CancellationError() }
            return frames
        } catch {
            await stop()
            throw error
        }
    }

    func stop() async {
        if let shutdown {
            await shutdown.value
            return
        }

        // Never race stopCapture against startCapture. Multiple callers await the same teardown.
        let shutdown = Task { [stream, output, startup] in
            guard let output else { return }
            if let stream, let startup {
                if case .success = await startup.result {
                    try? await stream.stopCapture()
                }
                try? stream.removeStreamOutput(output, type: .screen)
            }
            await output.finishAfterPendingFrames()
        }
        self.shutdown = shutdown
        self.stream = nil
        self.output = nil
        self.startup = nil
        await shutdown.value
    }
}

private final class ScrollFrameOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let queue = DispatchQueue(label: "com.snaplite.scroll.frames", qos: .userInitiated)
    private let continuation: AsyncThrowingStream<CGImage, Error>.Continuation

    init(_ continuation: AsyncThrowingStream<CGImage, Error>.Continuation) {
        self.continuation = continuation
    }

    func finishAfterPendingFrames() async {
        await withCheckedContinuation { done in
            queue.async { [continuation] in
                continuation.finish()
                done.resume()
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        continuation.finish(throwing: error)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, sample.dataReadiness == .ready,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(
                sample, createIfNecessary: false
              ) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: status) == .complete,
              let buffer = sample.imageBuffer else { return }

        autoreleasepool {
            guard let image = Self.copyFrame(buffer) else {
                continuation.finish(throwing: ScreenCaptureError.captureFailed("无法读取长截图画面"))
                return
            }
            continuation.yield(image)
        }
    }

    // A cropped CGImage can retain its entire source. Copy once here to return the IOSurface
    // immediately, even when the consumer or preview keeps an image for a long time.
    private static func copyFrame(_ buffer: CVPixelBuffer) -> CGImage? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        let height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard let address = CVPixelBufferGetBaseAddress(buffer),
              let bytes = CFDataCreate(nil, address.assumingMemoryBound(to: UInt8.self), stride * height),
              let provider = CGDataProvider(data: bytes) else { return nil }
        return CGImage(
            width: CVPixelBufferGetWidth(buffer), height: height,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
            space: CVImageBufferGetColorSpace(buffer)?.takeUnretainedValue() ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}
