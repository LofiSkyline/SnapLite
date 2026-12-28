import AppKit
import SwiftUI

/// The selection is in global AppKit coordinates. Only the small control panel receives input.
@MainActor
final class ScrollCapturePanel {
    private let border: NSPanel
    private let controls: NSPanel
    private let state = ScrollPanelState()

    init(
        selectionOnScreen: CGRect,
        screenFrame: CGRect,
        onFinish: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onSave: @escaping () -> Void
    ) {
        let outline = selectionOnScreen.insetBy(dx: -2, dy: -2).intersection(screenFrame)
        border = Self.makePanel(frame: outline)
        border.ignoresMouseEvents = true
        border.hasShadow = false
        let ring = NSView(frame: CGRect(origin: .zero, size: outline.size))
        ring.wantsLayer = true
        ring.layer?.borderColor = NSColor.systemBlue.cgColor
        ring.layer?.borderWidth = 2
        ring.layer?.cornerRadius = 4
        border.contentView = ring

        let visible = NSScreen.screens.first { $0.frame == screenFrame }?.visibleFrame ?? screenFrame
        let layout = Self.placement(for: selectionOnScreen, in: visible.insetBy(dx: 10, dy: 10))
        controls = Self.makePanel(frame: layout.frame)
        controls.title = "长截图预览"
        controls.isMovableByWindowBackground = true
        controls.hasShadow = true
        let view = ScrollPanelView(
            state: state,
            compact: layout.compact,
            onFinish: onFinish,
            onCancel: onCancel,
            onSave: onSave
        )
        .frame(width: layout.frame.width, height: layout.frame.height)
        controls.contentView = NSHostingView(rootView: view)
    }

    func show() {
        bringForward()
    }

    func bringForward() {
        border.orderFrontRegardless()
        controls.orderFrontRegardless()
    }

    func update(preview: CGImage?, message: String?, busy: Bool, finishTitle: String) {
        state.preview = preview
        state.message = message
        state.busy = busy
        state.finishTitle = finishTitle
    }

    func close() {
        controls.orderOut(nil)
        border.orderOut(nil)
        controls.contentView = nil
        state.preview = nil
    }

    private static func makePanel(frame: CGRect) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }

    private static func placement(for selection: CGRect, in screen: CGRect) -> (frame: CGRect, compact: Bool) {
        let gap: CGFloat = 14
        let compact = CGSize(width: 258, height: 122)

        // Prefer a tall preview beside the selection, then a horizontal one above or below it.
        for size in [CGSize(width: 184, height: 322), compact] {
            let x = max(screen.minX, min(selection.midX - size.width / 2, screen.maxX - size.width))
            let y = max(screen.minY, min(selection.midY - size.height / 2, screen.maxY - size.height))
            let origins = [
                CGPoint(x: selection.maxX + gap, y: y),
                CGPoint(x: selection.minX - size.width - gap, y: y),
                CGPoint(x: x, y: selection.minY - size.height - gap),
                CGPoint(x: x, y: selection.maxY + gap)
            ]
            for origin in origins {
                let frame = CGRect(origin: origin, size: size)
                if screen.contains(frame) { return (frame, size == compact) }
            }
        }

        // With a full-screen selection, leave the pointer free to scroll immediately.
        let mouse = NSEvent.mouseLocation
        let x = mouse.x < screen.midX ? screen.maxX - compact.width : screen.minX
        let y = mouse.y < screen.midY ? screen.maxY - compact.height : screen.minY
        return (CGRect(origin: CGPoint(x: x, y: y), size: compact), true)
    }
}

@MainActor
private final class ScrollPanelState: ObservableObject {
    @Published var preview: CGImage?
    @Published var message: String?
    @Published var busy = true
    @Published var finishTitle = "完成"
}

private struct ScrollPanelView: View {
    @ObservedObject var state: ScrollPanelState
    let compact: Bool
    let onFinish: () -> Void
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        Group {
            if compact {
                HStack(spacing: 10) {
                    thumbnail.frame(width: 76)
                    VStack(spacing: 4) {
                        header
                        Spacer(minLength: 0)
                        actions
                    }
                }
            } else {
                VStack(spacing: 10) {
                    header
                    thumbnail
                    actions
                }
            }
        }
        .padding(compact ? 10 : 13)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.separator)
                .allowsHitTesting(false)
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Button(action: onCancel) {
                Image(systemName: "xmark").frame(width: 22, height: 22)
            }
            .help("取消长截图")
            .accessibilityLabel("取消长截图")

            Text("长截图预览")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())

            Button(action: onSave) {
                Image(systemName: "square.and.arrow.down").frame(width: 22, height: 22)
            }
            .disabled(state.busy || state.preview == nil)
            .help("保存 PNG")
            .accessibilityLabel("保存 PNG")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    private var thumbnail: some View {
        ZStack {
            if let image = state.preview {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            } else if state.busy {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }

    @ViewBuilder
    private var actions: some View {
        if let message = state.message {
            Text(message)
                .font(.system(size: 11.5))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .lineLimit(compact ? 2 : 4)
                .help(message)
        }
        Button(action: onFinish) {
            Text(state.finishTitle)
                .frame(maxWidth: .infinity, minHeight: 22)
        }
        .buttonStyle(.borderedProminent)
        .tint(.blue)
        .controlSize(.large)
        .disabled(state.busy || state.preview == nil)
    }
}
