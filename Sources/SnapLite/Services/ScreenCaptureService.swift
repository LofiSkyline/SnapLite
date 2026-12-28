import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

enum ScreenCaptureError: LocalizedError {
    case displayNotFound
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return "未找到当前鼠标所在的显示器。"
        case .captureFailed(let message):
            return "截屏失败：\(message)"
        }
    }
}

struct DisplaySnapshot: Sendable {
    let image: CGImage
    let screenFrame: CGRect
    let backingScaleFactor: CGFloat
    let displayID: CGDirectDisplayID
    var windowRects: [CGRect] = []
}

@MainActor
enum ScreenCaptureService {
    static func hasPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    static func checkAccess(preflight: () -> Bool, request: () -> Bool) -> Bool {
        // Permission may be granted by the request itself, or become visible
        // on the next check when the user returns from System Settings.
        preflight() || request() || preflight()
    }

    static func requestPermissionAndShowAlertIfNeeded() -> Bool {
        guard !showingAccessPrompt else { return false }
        showingAccessPrompt = true
        defer { showingAccessPrompt = false }
        if checkAccess(preflight: hasPermission, request: CGRequestScreenCaptureAccess) { return true }
        showAccessHelp()
        return false
    }

    static func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == SCStreamErrorDomain && nsError.code == SCStreamError.Code.userDeclined.rawValue
    }

    private static var showingAccessPrompt = false

    static func showAccessHelp() {
        let alert = NSAlert()
        alert.messageText = "屏幕录制权限尚未生效"
        alert.informativeText = """
        请在「隐私与安全性 → 屏幕与系统音频录制」中允许 SnapLite，然后退出并重新打开应用。

        如果开关已打开但重启后仍然提示，请移除旧的 SnapLite 条目，再添加当前应用。

        \(Bundle.main.bundleURL.path)
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "在访达中显示")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            openAccessSettings()
        case .alertSecondButtonReturn:
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        default:
            break
        }
    }

    static func openAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    static func activeScreenUnderMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Share one enumeration and request all independent frames together.
    static func captureDesktop() async throws -> DesktopSnapshot {
        let screens = NSScreen.screens
        guard let primary = screens.first else { throw ScreenCaptureError.displayNotFound }
        let primaryTop = primary.frame.maxY
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let pid = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == pid }
        let windows = content.windows.filter {
            $0.isOnScreen && $0.windowLayer == 0 && $0.owningApplication?.processID != pid
        }.map(\.frame)

        var requests: [Task<DisplaySnapshot, Error>] = []
        defer { for request in requests { request.cancel() } }
        for screen in screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let display = content.displays.first(where: { $0.displayID == id.uint32Value }) else {
                throw ScreenCaptureError.displayNotFound
            }
            let frame = screen.frame
            let scale = screen.backingScaleFactor
            let origin = CGPoint(x: frame.minX, y: primaryTop - frame.maxY)
            let localWindows = windows.compactMap { window -> CGRect? in
                let rect = window.offsetBy(dx: -origin.x, dy: -origin.y)
                    .intersection(CGRect(origin: .zero, size: frame.size))
                return rect.width >= 24 && rect.height >= 20 ? rect : nil
            }
            requests.append(Task { @MainActor in
                try Task.checkCancellation()
                let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
                let config = SCStreamConfiguration()
                config.width = Int((frame.width * scale).rounded())
                config.height = Int((frame.height * scale).rounded())
                config.showsCursor = false
                config.pixelFormat = kCVPixelFormatType_32BGRA
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                return DisplaySnapshot(image: image, screenFrame: frame, backingScaleFactor: scale,
                                       displayID: display.displayID, windowRects: localWindows)
            })
        }
        var snapshots: [DisplaySnapshot] = []
        for request in requests {
            snapshots.append(try await request.value)
            try Task.checkCancellation()
        }
        return DesktopSnapshot(displays: snapshots)
    }

    static func captureRect(on displayID: CGDirectDisplayID, sourceRect: CGRect?, scale: CGFloat) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenCaptureError.displayNotFound
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { $0.processID == ownPID }
        let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])

        let config = SCStreamConfiguration()
        if let rect = sourceRect, rect.width >= 2, rect.height >= 2 {
            config.sourceRect = rect
            config.width = Int((rect.width * scale).rounded())
            config.height = Int((rect.height * scale).rounded())
        } else {
            config.width = Int((CGFloat(display.width) * scale).rounded())
            config.height = Int((CGFloat(display.height) * scale).rounded())
        }
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
