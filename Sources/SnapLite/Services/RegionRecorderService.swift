@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum RecordingFormat: String, CaseIterable, Identifiable, Sendable {
    case mp4
    case gif

    var id: String { rawValue }
    var displayName: String { rawValue.uppercased() }
    var fileExtension: String { rawValue }
}

private struct RecordingError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct RecordingSaveError: LocalizedError {
    let file: URL
    let reason: String
    var errorDescription: String? { "无法保存到桌面。\(reason)" }
}

/// ScreenCaptureKit sample times and the host clock share the same timeline.
/// Subtract the duration of pauses even when no frames arrive while paused.
struct RecordingClock {
    private var pauseStart: Double?
    private var pausedDuration: Double = 0

    mutating func setPaused(_ paused: Bool, at time: Double) {
        if paused, pauseStart == nil {
            pauseStart = time
        } else if !paused, let start = pauseStart {
            pausedDuration += max(0, time - start)
            pauseStart = nil
        }
    }

    func time(at timestamp: Double) -> Double? {
        pauseStart == nil && timestamp.isFinite ? timestamp - pausedDuration : nil
    }

    func end(at timestamp: Double) -> Double {
        (pauseStart ?? timestamp) - pausedDuration
    }
}

/// Keep just the most recent frame so its delay includes periods when the
/// desktop is stationary. ImageIO writes earlier frames directly to disk.
final class GIFEncoder {
    private let url: URL
    private var destination: CGImageDestination?
    private var pending: (image: CGImage, time: Double)?
    private var count = 0

    init(url: URL) throws {
        self.url = url
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 0, nil) else {
            throw RecordingError("无法创建 GIF 文件")
        }
        destination = dest
        CGImageDestinationSetProperties(dest, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)
    }

    func append(_ image: CGImage, at time: Double) {
        if let pending, time <= pending.time { return }
        writePending(until: time)
        pending = (image, time)
    }

    private func writePending(until time: Double) {
        guard let destination, let pending else { return }
        let delay = min(655.35, max(0.02, time - pending.time))
        CGImageDestinationAddImage(destination, pending.image, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]
        ] as CFDictionary)
        count += 1
        self.pending = nil
    }

    func finish(at time: Double) throws {
        guard let dest = destination, pending != nil else { throw RecordingError("未收到可用的录制画面") }
        writePending(until: time)
        destination = nil
        guard CGImageDestinationFinalize(dest),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) == count,
              CGImageSourceGetStatus(source) == .statusComplete else {
            throw RecordingError("GIF 保存失败，请检查磁盘剩余空间")
        }
    }
}

@MainActor
final class RegionRecorderService {
    private var stream: SCStream?
    private var output: RecordingOutput?
    private var outputURL: URL?

    func start(
        displayID: CGDirectDisplayID, sourceRect: CGRect, scale: CGFloat,
        format: RecordingFormat, outputURL: URL,
        onFailure: @escaping @MainActor @Sendable (String) -> Void
    ) async throws {
        guard stream == nil else { throw RecordingError("录屏已启动") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenCaptureError.displayNotFound
        }
        let ownApp = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = max(16, Int((sourceRect.width * scale).rounded()) / 2 * 2)
        config.height = max(16, Int((sourceRect.height * scale).rounded()) / 2 * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: format == .mp4 ? 60 : 12)
        config.queueDepth = 3
        config.showsCursor = true
        config.pixelFormat = kCVPixelFormatType_32BGRA

        let output = try RecordingOutput(width: config.width, height: config.height, format: format, onFailure: onFailure)
        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            try await stream.startCapture()
        } catch {
            try? stream.removeStreamOutput(output, type: .screen)
            try? await output.finish(save: false)
            throw error
        }
        self.output = output
        self.stream = stream
        self.outputURL = outputURL
    }

    func setPaused(_ paused: Bool) {
        output?.setPaused(paused)
    }

    func stop(save: Bool) async throws -> URL? {
        guard let stream, let output, let url = outputURL else { return nil }
        self.stream = nil
        self.output = nil
        self.outputURL = nil
        try? await stream.stopCapture()
        try? stream.removeStreamOutput(output, type: .screen)
        try await output.finish(save: save)
        guard save else { return nil }
        // Avoid deleting or overwriting a pre-existing file with the same name.
        do {
            try FileManager.default.moveItem(at: output.file, to: url)
        } catch {
            // The complete file is still recoverable even if Desktop access was denied.
            throw RecordingSaveError(file: output.file, reason: error.localizedDescription)
        }
        return url
    }
}

/// Encoder state is confined to the serial sample queue, including pause,
/// cancellation and finalization. Only the error callback crosses to AppKit.
private final class RecordingOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.snaplite.recorder.frames", qos: .userInitiated)
    let file: URL
    private let onFailure: @MainActor @Sendable (String) -> Void
    private var clock = RecordingClock()
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var gif: GIFEncoder?
    private var context: CIContext?
    private var firstTimestamp: Double?
    private var lastTimestamp: Double?
    private var failure: String?
    private var didFinish = false
    private var keepFile = false

    init(width: Int, height: Int, format: RecordingFormat, onFailure: @escaping @MainActor @Sendable (String) -> Void) throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("SnapLite-\(UUID()).\(format.fileExtension)")
        self.onFailure = onFailure
        super.init()
        switch format {
        case .mp4:
            let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: max(2_500_000, width * height * 4), AVVideoExpectedSourceFrameRateKey: 60
                ]
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw RecordingError("所选范围不支持 H.264 编码") }
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? RecordingError("无法启动 MP4 编码") }
            self.writer = writer
            self.input = input
        case .gif:
            gif = try GIFEncoder(url: file)
            context = CIContext(options: [.cacheIntermediates: false])
        }
    }

    deinit {
        if !keepFile { try? FileManager.default.removeItem(at: file) }
    }

    func setPaused(_ paused: Bool) {
        let time = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        queue.async { self.clock.setPaused(paused, at: time) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let message = error.localizedDescription
        queue.async { self.fail(message) }
    }

    private func fail(_ message: String) {
        guard !didFinish, failure == nil else { return }
        failure = message
        Task { @MainActor [onFailure] in onFailure(message) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !didFinish, failure == nil, type == .screen, sample.isValid, sample.dataReadiness == .ready,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: status) == .complete,
              let time = clock.time(at: sample.presentationTimeStamp.seconds),
              time > (lastTimestamp ?? -.infinity), let buffer = sample.imageBuffer else { return }

        autoreleasepool {
            if let writer, let input {
                guard writer.status == .writing else {
                    fail(writer.error?.localizedDescription ?? "MP4 编码中断")
                    return
                }
                guard input.isReadyForMoreMediaData else { return }
                if firstTimestamp == nil { writer.startSession(atSourceTime: .zero) }
                var timing = CMSampleTimingInfo(duration: sample.duration,
                    presentationTimeStamp: CMTime(seconds: time - (firstTimestamp ?? time), preferredTimescale: 60000),
                    decodeTimeStamp: .invalid)
                var retimed: CMSampleBuffer?
                guard CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample,
                    sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &retimed) == noErr,
                      let retimed, input.append(retimed) else {
                    fail(writer.error?.localizedDescription ?? "无法写入录屏画面")
                    return
                }
            } else if let gif, let context {
                let ciImage = CIImage(cvPixelBuffer: buffer)
                guard let image = context.createCGImage(ciImage, from: ciImage.extent) else {
                    fail("无法读取 GIF 画面")
                    return
                }
                gif.append(image, at: time)
            }
            if firstTimestamp == nil { firstTimestamp = time }
            lastTimestamp = time
        }
    }

    func finish(save: Bool) async throws {
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            queue.async {
                self.didFinish = true
                let end = self.clock.end(at: CMClockGetTime(CMClockGetHostTimeClock()).seconds)
                guard save, self.failure == nil, let first = self.firstTimestamp else {
                    self.writer?.cancelWriting()
                    self.gif = nil
                    if save {
                        completion.resume(throwing: RecordingError(self.failure ?? "未收到可用的录制画面"))
                    } else {
                        completion.resume()
                    }
                    return
                }
                if let writer = self.writer, let input = self.input {
                    guard writer.status == .writing else {
                        completion.resume(throwing: writer.error ?? RecordingError("MP4 写入中断"))
                        return
                    }
                    let duration = max(end - first, (self.lastTimestamp ?? first) - first + 1.0 / 60)
                    writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: 60000))
                    input.markAsFinished()
                    writer.finishWriting {
                        self.queue.async {
                            if self.writer?.status == .completed {
                                self.keepFile = true
                                completion.resume()
                            } else {
                                completion.resume(throwing: self.writer?.error ?? RecordingError("MP4 保存失败"))
                            }
                        }
                    }
                } else if let gif = self.gif {
                    do {
                        try gif.finish(at: end)
                        self.keepFile = true
                        completion.resume()
                    } catch {
                        completion.resume(throwing: error)
                    }
                } else {
                    completion.resume(throwing: RecordingError("录制未启动"))
                }
            }
        }
    }
}
