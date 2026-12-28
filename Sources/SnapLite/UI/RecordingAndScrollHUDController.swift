import AppKit
import CoreGraphics
import SnapLiteCore
import SwiftUI

// MARK: - Dashed Border Click-Through Overlay

private final class DashedBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let inset = bounds.insetBy(dx: 2, dy: 2)
        let path = NSBezierPath(roundedRect: inset, xRadius: 8, yRadius: 8)
        NSColor(red: 1.0, green: 0.27, blue: 0.23, alpha: 0.95).setStroke()
        path.lineWidth = 2.5
        path.setLineDash([7, 5], count: 2, phase: 0)
        path.stroke()
    }
}

// MARK: - Region Recording HUD Controller

@MainActor
final class RecordingHUDController {
    private let displayID: CGDirectDisplayID
    private let selectionRect: CGRect
    private let screenFrame: CGRect
    private let scale: CGFloat
    private weak var coordinator: AppCoordinator?

    private let recorder = RegionRecorderService()
    private var borderWindow: NSWindow?
    private var barPanel: NSPanel?
    private var timer: Timer?
    private var pendingFailure: String?
    private var closed = false
    private let state = RecordingBarState()

    init(
        displayID: CGDirectDisplayID,
        selectionRect: CGRect,
        screenFrame: CGRect,
        scale: CGFloat,
        coordinator: AppCoordinator
    ) {
        self.displayID = displayID
        self.selectionRect = selectionRect
        self.screenFrame = screenFrame
        self.scale = scale
        self.coordinator = coordinator
    }

    func show() {
        let appKitRect = CGRect(
            x: screenFrame.minX + selectionRect.minX,
            y: screenFrame.maxY - selectionRect.maxY,
            width: selectionRect.width,
            height: selectionRect.height
        )
        let bw = NSWindow(contentRect: appKitRect, styleMask: [.borderless], backing: .buffered, defer: false)
        bw.level = .floating
        bw.isReleasedWhenClosed = false
        bw.isOpaque = false
        bw.backgroundColor = .clear
        bw.ignoresMouseEvents = true
        bw.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        bw.contentView = DashedBorderView(frame: NSRect(origin: .zero, size: appKitRect.size))
        bw.orderFrontRegardless()
        borderWindow = bw

        let barW: CGFloat = 560
        let barH: CGFloat = 52
        let barX = max(screenFrame.minX + 16, min(appKitRect.midX - barW / 2, screenFrame.maxX - barW - 16))
        let preferredY = appKitRect.minY - barH - 12
        let barY = preferredY >= screenFrame.minY + 24 ? preferredY :
            min(screenFrame.maxY - barH - 40, appKitRect.maxY + 12)
        let p = NSPanel(
            contentRect: NSRect(x: barX, y: barY, width: barW, height: barH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = RecordingControlBarView(
            state: state,
            sizeText: "\(Int(selectionRect.width))×\(Int(selectionRect.height))",
            onStartToggle: { [weak self] in
                Task { await self?.toggleStartStop() }
            },
            onPauseToggle: { [weak self] in
                self?.togglePause()
            },
            onCancel: { [weak self] in
                Task { await self?.cancelAndClose() }
            }
        )
        p.contentView = NSHostingView(rootView: view)
        p.orderFrontRegardless()
        barPanel = p
    }

    func bringForward() {
        borderWindow?.orderFrontRegardless()
        barPanel?.orderFrontRegardless()
    }

    private func toggleStartStop() async {
        guard !closed, !state.busy else { return }
        state.busy = true
        defer { state.busy = false }
        if !state.isRecording {
            pendingFailure = nil
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser
            let filename = "SnapLite-Rec-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(4))"
            let dest = desktop.appendingPathComponent(filename).appendingPathExtension(state.format.fileExtension)
            do {
                try await recorder.start(
                    displayID: displayID, sourceRect: selectionRect, scale: scale,
                    format: state.format, outputURL: dest
                ) { [weak self] reason in
                    self?.recordingFailed(reason)
                }
                guard !closed, pendingFailure == nil else {
                    _ = try? await recorder.stop(save: false)
                    if !closed, let pendingFailure { showError(pendingFailure) }
                    return
                }
                state.isRecording = true
                state.isPaused = false
                state.elapsedDeciseconds = 0
                timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.state.isRecording, !self.state.isPaused else { return }
                        self.state.elapsedDeciseconds += 1
                    }
                }
            } catch {
                if !closed { showError(error.localizedDescription) }
            }
        } else {
            timer?.invalidate()
            timer = nil
            do {
                guard let url = try await recorder.stop(save: true) else {
                    state.isRecording = false
                    close()
                    return
                }
                state.isRecording = false
                let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                coordinator?.appendHistory(CaptureRecord(
                    title: url.lastPathComponent, kind: state.format == .gif ? .gif : .recording,
                    byteSize: Int64(bytes), fileURL: url
                ))
                coordinator?.showToast("录屏已保存到桌面")
                close()
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch let failure as RecordingSaveError {
                state.isRecording = false
                close()
                let alert = NSAlert()
                alert.messageText = "录屏已完成，但未能移到桌面"
                alert.informativeText = "\(failure.reason)\n请在访达中将临时文件移到其他位置。"
                alert.addButton(withTitle: "在访达中显示")
                alert.runModal()
                NSWorkspace.shared.activateFileViewerSelecting([failure.file])
            } catch {
                state.isRecording = false
                close()
                showError(error.localizedDescription)
            }
        }
    }

    private func recordingFailed(_ reason: String) {
        guard !closed else { return }
        pendingFailure = reason
        guard state.isRecording, !state.busy else { return }
        state.busy = true
        Task {
            _ = try? await recorder.stop(save: false)
            state.isRecording = false
            close()
            showError(reason)
        }
    }

    private func showError(_ reason: String) {
        let alert = NSAlert()
        alert.messageText = "录屏失败"
        alert.informativeText = reason
        alert.runModal()
    }

    private func togglePause() {
        guard !closed, state.isRecording, !state.busy else { return }
        state.isPaused.toggle()
        recorder.setPaused(state.isPaused)
    }

    private func cancelAndClose() async {
        guard !closed, !state.busy else { return }
        state.busy = true
        if state.isRecording {
            _ = try? await recorder.stop(save: false)
            state.isRecording = false
        }
        close()
    }

    func close() {
        guard !closed else { return }
        closed = true
        if state.isRecording, !state.busy {
            Task { [recorder] in _ = try? await recorder.stop(save: false) }
        }
        timer?.invalidate()
        timer = nil
        borderWindow?.orderOut(nil)
        borderWindow = nil
        barPanel?.orderOut(nil)
        barPanel?.contentView = nil
        barPanel = nil
        coordinator?.endRecording(self)
    }
}

@MainActor
private final class RecordingBarState: ObservableObject {
    @Published var busy = false
    @Published var isRecording = false
    @Published var isPaused = false
    @Published var format: RecordingFormat = .mp4
    @Published var elapsedDeciseconds = 0

    var formattedTime: String {
        let mins = elapsedDeciseconds / 600
        let secs = (elapsedDeciseconds % 600) / 10
        let deci = elapsedDeciseconds % 10
        return String(format: "%02d:%02d.%d", mins, secs, deci)
    }
}

private struct RecordingControlBarView: View {
    @ObservedObject var state: RecordingBarState
    let sizeText: String
    let onStartToggle: () -> Void
    let onPauseToggle: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(state.isRecording ? Color.red : Color.orange)
                .frame(width: 10, height: 10)
            Text(state.formattedTime)
                .font(.system(size: 14.5, weight: .bold, design: .monospaced))
                .foregroundColor(.white)
                .frame(width: 68, alignment: .leading)

            Text(sizeText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(.white.opacity(0.75))

            Picker("", selection: $state.format) {
                ForEach(RecordingFormat.allCases) { f in
                    Text(f.displayName).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 108)
            .disabled(state.isRecording)

            if state.isRecording {
                Button(state.isPaused ? "继续" : "暂停", action: onPauseToggle)
                    .buttonStyle(.bordered)
            }

            Button(action: onStartToggle) {
                Text(state.busy ? "处理中…" : state.isRecording ? "停止保存" : "开始录制")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(state.isRecording ? .red : .blue)

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
            }
            .buttonStyle(.plain)
            .help(state.isRecording ? "取消并丢弃录屏" : "退出录屏")
            .foregroundColor(.white.opacity(0.75))
        }
        .disabled(state.busy)
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.10, green: 0.11, blue: 0.15).opacity(0.92))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.16), lineWidth: 1))
        )
        .preferredColorScheme(.dark)
    }
}
