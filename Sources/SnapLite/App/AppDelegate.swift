import AppKit
import Combine
import Foundation
import ImageIO
import OSLog
import SnapLiteCore
import SwiftUI
import UniformTypeIdentifiers

enum CaptureLaunchMode: Sendable {
    case standard
    case fullScreen
    case ocr
    case scrollCapture
    case recordRegion
}

@MainActor
final class AppCoordinator: ObservableObject {
    @Published private(set) var mainMemoryMB: Double = 0
    @Published var recentCaptures: [CaptureRecord] = []
    @Published var toastMessage: String?
    @Published private(set) var preparingOCR = false
    @Published private(set) var screenAccessGranted = false
    private let captureLog = Logger(subsystem: "com.snaplite.macos", category: "ScreenAccess")

    let cacheDir: URL

    private var toastTimer: Timer?
    private var pendingCapture: Task<Void, Never>?
    private var overlayController: CaptureOverlayWindowController?
    private var pinControllers: [UUID: PinPanelController] = [:]
    private var ocrController: OCRResultPanelController?
    private var studioController: BeautifyStudioWindowController?
    private var recordingController: RecordingHUDController?
    private var scrollController: ScrollCaptureHUDController?

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheDir = caches.appendingPathComponent("SnapLite", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    func refreshTelemetry() {
        mainMemoryMB = MemoryMonitor.currentFootprintMB()
    }

    func refreshScreenAccess() {
        screenAccessGranted = ScreenCaptureService.hasPermission()
        captureLog.notice("Screen recording preflight granted=\(self.screenAccessGranted, privacy: .public)")
    }

    func showToast(_ message: String) {
        toastMessage = message
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.toastMessage = nil
            }
        }
    }

    // MARK: - Actions

    func prepareOCR() {
        preparingOCR = true
        let preparation = VisionOCRService.prewarm()
        Task {
            await preparation.value
            preparingOCR = false
        }
    }

    func perform(_ action: GlobalHotKeyAction) {
        switch action {
        case .capture:
            startCapture(mode: .standard)
        case .fullScreen:
            startCapture(mode: .fullScreen)
        case .ocr:
            startCapture(mode: .ocr)
        case .scrollCapture:
            startCapture(mode: .scrollCapture)
        case .recordRegion:
            startCapture(mode: .recordRegion)
        case .pinClipboard:
            pinClipboardImage()
        }
    }

    func startCapture(mode: CaptureLaunchMode = .standard) {
        if mode == .recordRegion, let recordingController {
            recordingController.bringForward()
            return
        }
        if let scrollController {
            scrollController.bringForward()
            return
        }
        guard ScreenCaptureService.requestPermissionAndShowAlertIfNeeded() else {
            refreshScreenAccess()
            return
        }
        dismissOverlay()

        pendingCapture = Task {
            do {
                let desktop = try await ScreenCaptureService.captureDesktop()
                guard !Task.isCancelled, self.scrollController == nil else { return }
                if mode == .fullScreen {
                    let image = await Task.detached(priority: .userInitiated) {
                        desktop.tiles.count == 1 ? desktop.tiles[0].snapshot.image : desktop.crop(desktop.bounds)
                    }.value
                    guard !Task.isCancelled else { return }
                    guard let image else { throw ScreenCaptureError.captureFailed("无法生成全屏图片，请缩小截取范围。") }
                    self.copyImageToClipboard(image, title: "全屏截图")
                    return
                }
                let controller = CaptureOverlayWindowController(
                    desktop: desktop,
                    initialMode: mode,
                    coordinator: self
                )
                self.overlayController = controller
                controller.show()
            } catch {
                guard !Task.isCancelled else { return }
                if ScreenCaptureService.isPermissionError(error) {
                    refreshScreenAccess()
                    ScreenCaptureService.showAccessHelp()
                } else {
                    showToast("截屏失败：\(error.localizedDescription)")
                }
            }
        }
    }

    func dismissOverlay() {
        pendingCapture?.cancel()
        pendingCapture = nil
        overlayController?.close()
        overlayController = nil
    }

    func pinClipboardImage() {
        let pasteboard = NSPasteboard.general
        if let image = NSImage(pasteboard: pasteboard),
           let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            pin(image: cgImage, title: "剪贴板贴图")
        } else {
            showToast("剪贴板中没有图片")
        }
    }

    func pin(image: CGImage, title: String = "悬浮贴图") {
        let id = UUID()
        let controller = PinPanelController(id: id, image: image, title: title, coordinator: self)
        pinControllers[id] = controller
        controller.show()
    }

    func removePin(id: UUID) {
        pinControllers[id]?.close()
        pinControllers.removeValue(forKey: id)
    }

    func openBeautifyStudio(with image: CGImage) {
        studioController?.close()
        let controller = BeautifyStudioWindowController(sourceImage: image, coordinator: self)
        studioController = controller
        controller.show()
    }

    func didCloseStudio(_ controller: BeautifyStudioWindowController) {
        if studioController === controller { studioController = nil }
    }

    func runVisionOCR(on image: CGImage) {
        runVisionOCR(job: OCRJob(image: image))
    }

    func runVisionOCR(job: OCRJob) {
        ocrController?.close()
        let controller = OCRResultPanelController(job: job, coordinator: self)
        ocrController = controller
        controller.show()
    }

    func didCloseOCR(_ controller: OCRResultPanelController) {
        if ocrController === controller { ocrController = nil }
    }

    func startRegionRecording(snapshot: DisplaySnapshot, selectionRect: CGRect) {
        dismissOverlay()
        if let recordingController {
            recordingController.bringForward()
            return
        }
        let controller = RecordingHUDController(
            displayID: snapshot.displayID,
            selectionRect: selectionRect,
            screenFrame: snapshot.screenFrame,
            scale: snapshot.backingScaleFactor,
            coordinator: self
        )
        recordingController = controller
        controller.show()
    }

    func endRecording(_ controller: RecordingHUDController) {
        if recordingController === controller { recordingController = nil }
    }

    func startScrollCapture(snapshot: DisplaySnapshot, selectionRect: CGRect) {
        dismissOverlay()
        if let scrollController {
            scrollController.bringForward()
            return
        }
        let scale = snapshot.backingScaleFactor
        let pixelRect = selectionRect.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        let aligned = pixelRect.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        let controller = ScrollCaptureHUDController(snapshot: snapshot, selection: aligned, coordinator: self)
        scrollController = controller
        // Give the original application focus again. The preview is nonactivating.
        if NSApp.isActive { NSApp.deactivate() }
        controller.show(initialImage: snapshot.image.cropping(to: pixelRect))
    }

    func endScrollCapture(_ controller: ScrollCaptureHUDController) {
        if scrollController === controller { scrollController = nil }
    }

    // MARK: - Persistence & Clipboard

    @discardableResult
    func copyImageToClipboard(_ image: CGImage, title: String = "截屏", kind: CaptureKind = .screenshot) -> Int64 {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            return 0
        }
        return copyPNGToClipboard(pngData, title: title, kind: kind) ? Int64(pngData.count) : 0
    }

    func copyPNGToClipboard(_ pngData: Data, title: String, kind: CaptureKind) -> Bool {
        let pb = NSPasteboard.general
        pb.clearContents()
        guard pb.setData(pngData, forType: .png) else { return false }
        recordCapture(data: pngData, title: title, kind: kind, ext: "png")
        showToast("已复制到剪贴板（\(CaptureRecord(title: title, kind: kind, byteSize: Int64(pngData.count)).formattedSize)）")
        return true
    }

    func copyTextToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    func saveImageWithPanel(_ image: CGImage, defaultName: String = "SnapLite-\(Int(Date().timeIntervalSince1970)).png") {
        let panel = NSSavePanel()
        panel.directoryURL = UserDefaults.standard.url(forKey: "SnapLite.lastSaveDirectory")
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = defaultName
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            if Self.writePNG(image, to: url) {
                UserDefaults.standard.set(url.deletingLastPathComponent(), forKey: "SnapLite.lastSaveDirectory")
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
                let record = CaptureRecord(title: url.lastPathComponent, kind: .screenshot, byteSize: size, fileURL: url)
                appendHistory(record)
                showToast("已保存到 \(url.lastPathComponent)")
            }
        }
    }

    static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return false
        }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }

    func recordCapture(data: Data, title: String, kind: CaptureKind, ext: String) {
        let fileURL = cacheDir.appendingPathComponent("\(UUID().uuidString).\(ext)")
        guard (try? data.write(to: fileURL, options: .atomic)) != nil else { return }
        let record = CaptureRecord(title: title, kind: kind, byteSize: Int64(data.count), fileURL: fileURL)
        appendHistory(record)
    }

    func recordOCR(text: String, title: String = "OCR 识字") {
        let record = CaptureRecord(title: title, kind: .ocr, byteSize: Int64(text.utf8.count), ocrText: text)
        appendHistory(record)
    }

    func appendHistory(_ record: CaptureRecord) {
        recentCaptures.insert(record, at: 0)
        if recentCaptures.count > 12 {
            let dropped = recentCaptures.removeLast()
            if let url = dropped.fileURL, url.deletingLastPathComponent() == cacheDir {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func reopenRecord(_ record: CaptureRecord) {
        if let ocrText = record.ocrText {
            copyTextToClipboard(ocrText)
            showToast("已复制历史 OCR 文本")
            return
        }
        guard let url = record.fileURL else { return }
        if record.kind == .recording || record.kind == .gif {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        guard
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return
        }
        openBeautifyStudio(with: img)
    }

    func cleanupBeforeQuit() {
        dismissOverlay()
        ocrController?.close()
        studioController?.close()
        recordingController?.close()
        scrollController?.close()
        toastTimer?.invalidate()
        HotKeyManager.shared.unregisterAll()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let coordinator = AppCoordinator()
    private var statusItem: NSStatusItem?
    private var menuPanel: MenuBarPanel?
    private let hotKeySettings = HotKeySettingsWindow()
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        coordinator.refreshScreenAccess()
        setupStatusItem()
        setupMenuPanel()
        registerHotKeys()
        coordinator.prepareOCR()

        coordinator.$recentCaptures
            .map(\.isEmpty)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.menuPanel?.refreshSize() }
            .store(in: &cancellables)
    }

    func applicationWillTerminate(_ notification: Notification) {
        menuPanel?.dismiss()
        coordinator.cleanupBeforeQuit()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = SnapLiteIcon.menuBar
            button.imagePosition = .imageOnly
            button.title = ""
            button.setAccessibilityLabel("SnapLite")
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) {
                item.expandedInterfaceDelegate = self
            } else {
                configureButton(button)
            }
            #else
            configureButton(button)
            #endif
        }
        statusItem = item
    }

    private func configureButton(_ button: NSStatusBarButton) {
        button.target = self
        button.action = #selector(toggleMenu(_:))
        button.sendAction(on: .leftMouseDown)
    }

    private func setupMenuPanel() {
        let view = MenuBarPopoverView(
            coordinator: coordinator,
            hotKeys: .shared,
            onClose: { [weak self] in self?.menuPanel?.dismiss() },
            onSettings: { [weak self] in self?.hotKeySettings.show() }
        )
        let panel = MenuBarPanel(content: view)
        panel.onDismiss = { [weak self] in
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) {
                self?.statusItem?.expandedInterfaceSession?.cancel()
            }
            #endif
        }
        menuPanel = panel
    }

    private func registerHotKeys() {
        HotKeyManager.shared.registerAll { [weak self] action in
            guard let self else { return }
            self.menuPanel?.dismiss()
            self.coordinator.perform(action)
        }
    }

    private func showMenu(from button: NSStatusBarButton) {
        coordinator.refreshTelemetry()
        coordinator.refreshScreenAccess()
        menuPanel?.present(from: button)
    }

    @objc private func toggleMenu(_ button: NSStatusBarButton) {
        if menuPanel?.isVisible == true {
            menuPanel?.dismiss()
        } else {
            showMenu(from: button)
        }
    }
}

#if compiler(>=6.4)
@available(macOS 27.0, *)
extension AppDelegate: @MainActor NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ item: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        guard let button = item.button, menuPanel != nil else { session.cancel(); return }
        showMenu(from: button)
    }

    func statusItemDidEndExpandedInterfaceSession(_ item: NSStatusItem, animated: Bool) {
        menuPanel?.dismiss()
    }
}
#endif
