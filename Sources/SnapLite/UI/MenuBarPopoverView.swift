import AppKit
import ImageIO
import SnapLiteCore
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var hotKeys: HotKeyManager
    var onClose: () -> Void
    var onSettings: () -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            menuContent
            ScrollView(.vertical) { menuContent }
        }
        .frame(idealWidth: MenuBarLayout.preferredWidth, maxWidth: MenuBarLayout.preferredWidth)
    }

    private var menuContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 10) {
                Image(nsImage: SnapLiteIcon.application)
                    .resizable()
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)

                Text("SnapLite")
                    .font(.system(size: 15, weight: .bold))

                Spacer()

                Button {
                    onClose()
                    onSettings()
                } label: {
                    Label("快捷键设置", systemImage: hotKeys.unavailable.isEmpty ? "keyboard" : "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(hotKeys.unavailable.isEmpty ? Color.secondary : Color.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: 4) {
                ForEach(GlobalHotKeyAction.allCases, id: \.self) { action in
                    actionRow(action)
                }
            }

            Divider().opacity(0.4)

            // Recent Captures Strip
            VStack(alignment: .leading, spacing: 6) {
                Text("最近截图")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.secondary)

                if coordinator.recentCaptures.isEmpty {
                    Text(captureHint)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary.opacity(0.8))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                } else {
                    HStack(spacing: 8) {
                        ForEach(coordinator.recentCaptures.prefix(3)) { record in
                            RecentThumbCard(record: record) {
                                onClose()
                                coordinator.reopenRecord(record)
                            }
                        }
                    }
                }
            }

            Divider().opacity(0.4)

            // Live Resource Telemetry Footer
            VStack(spacing: 6) {
                HStack {
                    HStack(spacing: 6) {
                        Circle().fill(Color.green).frame(width: 7, height: 7)
                        Text("主进程常驻")
                            .font(.system(size: 11.5))
                            .foregroundColor(.green)
                    }
                    Spacer()
                    Text(MemoryMonitor.formattedMB(coordinator.mainMemoryMB))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.green)
                }

                Button {
                    onClose()
                    ScreenCaptureService.openAccessSettings()
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(coordinator.screenAccessGranted ? Color.green : .orange)
                            .frame(width: 7, height: 7)
                        Text("屏幕录制权限")
                        Spacer()
                        Text(coordinator.screenAccessGranted ? "已允许" : "未生效，打开设置")
                            .foregroundStyle(coordinator.screenAccessGranted ? Color.secondary : .orange)
                        Image(systemName: "chevron.right")
                    }
                    .font(.system(size: 11.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.24))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
            )

            // Bottom row
            HStack {
                if let toast = coordinator.toastMessage {
                    Text(toast)
                        .font(.system(size: 11))
                        .foregroundColor(.accentColor)
                        .lineLimit(1)
                }
                Spacer()
                Button("退出 SnapLite") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
                .fixedSize()
            }
        }
        .padding(14)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var captureHint: String {
        guard let key = hotKeys.shortcuts[.capture], !hotKeys.unavailable.contains(.capture) else {
            return "点击「区域截图与批注」开始截屏"
        }
        return "按 \(key.label) 开始截屏"
    }

    private func actionRow(_ action: GlobalHotKeyAction) -> some View {
        Button {
            onClose()
            coordinator.perform(action)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: action.symbolName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(action == .ocr ? .cyan : (action == .recordRegion ? .blue : .primary))
                    .frame(width: 18)
                Text(action.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                if action == .ocr && coordinator.preparingOCR {
                    Text("预热中").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if hotKeys.unavailable.contains(action) {
                    Text("不可用").font(.system(size: 11)).foregroundStyle(.orange)
                } else if let shortcut = hotKeys.shortcuts[action] {
                    Text(shortcut.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
        }
        .buttonStyle(.plain)
    }
}

private struct RecentThumbCard: View {
    let record: CaptureRecord
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                // Let the card set the size. Panoramas and long screenshots
                // cannot influence the width or height of the surrounding menu.
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(record.kind == .ocr ? Color.cyan.opacity(0.22) : Color.primary.opacity(0.08))
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .overlay {
                        if record.kind == .ocr {
                            Text("OCR")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(.cyan)
                        } else if record.kind == .gif || record.kind == .recording {
                            Text(record.kind == .gif ? "GIF" : "MP4")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(.pink)
                        } else if let url = record.fileURL, let thumb = Self.loadThumbnail(url: url) {
                            Image(nsImage: thumb).resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo").foregroundColor(.secondary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(record.formattedSize)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(5)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        }
        .buttonStyle(.plain)
    }

    private static func loadThumbnail(url: URL) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 160
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}
