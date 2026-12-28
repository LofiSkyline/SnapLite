import AppKit
import ImageIO
import SnapLiteCore
import UniformTypeIdentifiers

/// All original-resolution image processing stays off the main actor.
private actor ScrollImageProcessor {
    private let capture = ScrollStitcher()

    func accept(_ image: CGImage) -> ScrollStitchStatus {
        capture.append(frame: image).status
    }

    func preview() -> CGImage? {
        capture.previewImage(maxSize: CGSize(width: 344, height: 468))
    }

    func png() -> Data? {
        autoreleasepool {
            guard let result = capture.finalizeImage() else { return nil }
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(dest, result, nil)
            guard CGImageDestinationFinalize(dest) else { return nil }
            return data as Data
        }
    }
}

@MainActor
final class ScrollCaptureHUDController {
    private enum Phase { case active, finishing, frozen, closed }
    private let displayID: CGDirectDisplayID
    private let selection: CGRect
    private let scale: CGFloat
    private let source: ScrollFrameSource
    private let processor = ScrollImageProcessor()
    private weak var coordinator: AppCoordinator?
    private let screenFrame: CGRect
    private lazy var panel: ScrollCapturePanel = {
        let rect = CGRect(x: screenFrame.minX + selection.minX,
                          y: screenFrame.maxY - selection.maxY,
                          width: selection.width, height: selection.height)
        return ScrollCapturePanel(
            selectionOnScreen: rect, screenFrame: screenFrame,
            onFinish: { [weak self] in self?.finish(save: false) },
            onCancel: { [weak self] in self?.close() },
            onSave: { [weak self] in self?.finish(save: true) }
        )
    }()
    private var phase = Phase.active
    private var captureTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var lossTask: Task<Void, Never>?
    private var receivingFrames = false
    private var preview: CGImage?
    private var message: String?
    private var partial = false

    init(snapshot: DisplaySnapshot, selection: CGRect, coordinator: AppCoordinator) {
        self.displayID = snapshot.displayID
        self.selection = selection
        screenFrame = snapshot.screenFrame
        scale = snapshot.backingScaleFactor
        self.coordinator = coordinator
        source = ScrollFrameSource(displayID: displayID, sourceRect: selection, scale: scale)
    }

    func show(initialImage: CGImage?) {
        panel.show()
        captureTask = Task {
            async let incoming = source.start()
            if let initialImage { await accept(initialImage) }
            do {
                let frames = try await incoming
                guard phase == .active else {
                    await source.stop()
                    return
                }
                receivingFrames = true
                updatePanel()
                for try await image in frames {
                    guard !Task.isCancelled else { break }
                    await accept(image)
                    if phase == .closed || partial { break }
                }
            } catch {
                if phase == .active {
                    freeze("采集已停止，\(error.localizedDescription)")
                }
            }
            await source.stop()
        }
    }

    func bringForward() { panel.bringForward() }

    private func accept(_ frame: CGImage) async {
        let status = await processor.accept(frame)
        guard phase == .active || phase == .finishing else { return }
        if status != .noOverlap, lossTask != nil {
            lossTask?.cancel()
            lossTask = nil
            message = nil
            updatePanel()
        }
        switch status {
        case .initial:
            preview = await processor.preview()
            guard phase == .active else { return }
            message = preview == nil ? "预览生成失败，请重试" : "在框内上下滚动"
            updatePanel()
        case .appended:
            message = nil
            schedulePreview()
        case .capacityReached:
            partial = true
            if phase == .active { freeze("已达到长度上限，请保存当前长图") }
        case .noOverlap:
            // Never interrupt the gesture. Ignore transient redraws and let
            // the next frame reacquire either end of the existing preview.
            guard phase == .active, lossTask == nil else { return }
            lossTask = Task {
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled, phase == .active else { return }
                message = "画面变化过大，已保留上次预览"
                updatePanel()
            }
        case .duplicateOrReverse, .stationary:
            break
        }
    }

    private func schedulePreview() {
        guard phase == .active, previewTask == nil else { return }
        previewTask = Task {
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            previewTask = nil
            let thumbnail = await processor.preview()
            guard phase == .active, let thumbnail else { return }
            preview = thumbnail
            updatePanel()
        }
    }

    private func freeze(_ warning: String) {
        guard phase != .closed else { return }
        phase = .frozen
        partial = true
        message = warning
        updatePanel()
    }

    private func updatePanel() {
        let busy = phase == .finishing
        let starting = phase == .active && !receivingFrames
        panel.update(preview: preview, message: starting ? "正在准备…" : message, busy: busy || starting,
                     finishTitle: busy ? "处理中…" : (partial ? "仅复制已截部分" : "完成"))
    }

    private func finish(save: Bool) {
        guard phase == .active || phase == .frozen, preview != nil else { return }
        let checkTail = phase == .active
        phase = .finishing
        message = nil
        previewTask?.cancel()
        lossTask?.cancel()
        updatePanel()
        exportTask = Task {
            // Stop production before draining the two buffered frames. The last
            // still image also covers a click immediately after a scroll gesture.
            await source.stop()
            await captureTask?.value
            guard phase == .finishing else { return }
            if checkTail && partial {
                freeze("已达到长度上限，请保存当前长图")
                return
            }
            if checkTail {
                let final = try? await ScreenCaptureService.captureRect(
                    on: displayID, sourceRect: selection, scale: scale
                )
                guard phase == .finishing else { return }
                var verified = false
                if let final {
                    let status = await processor.accept(final)
                    verified = status != .noOverlap && status != .capacityReached
                }
                let thumbnail = await processor.preview()
                guard phase == .finishing else { return }
                if let thumbnail { preview = thumbnail }
                if !verified {
                    freeze("最后一段未能确认，请检查预览")
                    return
                }
            }

            let data = await processor.png()
            guard phase == .finishing else { return }
            guard let data else {
                exportFailed("生成图片失败，请重试")
                return
            }
            if save {
                savePNG(data)
            } else if coordinator?.copyPNGToClipboard(data, title: "长截图", kind: .scroll) == true {
                close()
            } else {
                exportFailed("复制失败，可重试或另存图片")
            }
        }
    }

    private func savePNG(_ data: Data) {
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.png]
        dialog.nameFieldStringValue = "SnapLite-Long-\(Int(Date().timeIntervalSince1970)).png"
        dialog.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard dialog.runModal() == .OK, let url = dialog.url else {
            exportFailed("已停止截取，仍可复制或保存")
            return
        }
        guard phase == .finishing else { return }
        do {
            try data.write(to: url, options: .atomic)
            coordinator?.appendHistory(CaptureRecord(title: url.lastPathComponent, kind: .scroll,
                                                      byteSize: Int64(data.count), fileURL: url))
            close()
        } catch {
            exportFailed("保存失败，请重新选择位置")
        }
    }

    private func exportFailed(_ reason: String) {
        guard phase != .closed else { return }
        phase = .frozen
        message = reason
        updatePanel()
    }

    func close() {
        guard phase != .closed else { return }
        phase = .closed
        captureTask?.cancel()
        previewTask?.cancel()
        lossTask?.cancel()
        exportTask?.cancel()
        Task { [source] in await source.stop() }
        panel.close()
        coordinator?.endScrollCapture(self)
    }
}
