import AppKit
import CoreGraphics
import SwiftUI

@MainActor
final class PinPanelController: NSObject, NSWindowDelegate {
    let id: UUID
    private var panel: NSPanel?
    private weak var canvas: PinCanvas?
    private var image: CGImage?
    private weak var coordinator: AppCoordinator?
    private let title: String
    private let state = PinPanelState()
    private static let barHeight: CGFloat = 34
    private static let minimumSize = CGSize(width: 260, height: 98)

    init(id: UUID, image: CGImage, title: String, coordinator: AppCoordinator) {
        self.id = id
        self.image = image
        self.title = title
        self.coordinator = coordinator
        super.init()
    }

    func show() {
        guard let image, panel == nil else { return }
        let mouse = NSEvent.mouseLocation
        let panel = NSPanel(
            contentRect: NSRect(origin: mouse, size: Self.minimumSize),
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = title
        panel.minSize = Self.minimumSize
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self

        let root = NSView(frame: NSRect(origin: .zero, size: Self.minimumSize))
        root.wantsLayer = true
        root.layer?.cornerRadius = 10
        root.layer?.masksToBounds = true
        root.layer?.borderColor = NSColor.systemBlue.withAlphaComponent(0.7).cgColor
        root.layer?.borderWidth = 1
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let canvas = PinCanvas(frame: NSRect(x: 0, y: 0, width: root.bounds.width,
                                             height: root.bounds.height - Self.barHeight))
        canvas.autoresizingMask = [.width, .height]
        canvas.clipsToBounds = true
        canvas.image = image
        canvas.onScroll = { [weak self] in self?.scroll($0) }
        canvas.onClose = { [weak self] in self?.remove() }
        canvas.menu = contextMenu()
        canvas.toolTip = "滚轮缩放 · ⌃ 滚轮调整透明度 · 右键更多操作 · 双击关闭"
        root.addSubview(canvas)

        let toolbar = NSHostingView(rootView: PinToolbar(
            title: title, state: state,
            onScale: { [weak self] factor in self?.zoom(to: factor) },
            onOpacity: { [weak self] value in self?.setOpacity(value) },
            onOCR: { [weak self] in self?.recognize() },
            onCopy: { [weak self] in self?.copyImage() },
            onClose: { [weak self] in self?.remove() }
        ))
        toolbar.frame = NSRect(x: 0, y: canvas.bounds.height, width: root.bounds.width, height: Self.barHeight)
        toolbar.autoresizingMask = [.width, .minYMargin]
        root.addSubview(toolbar)
        panel.contentView = root
        self.canvas = canvas
        self.panel = panel
        zoom(to: nil, at: mouse)
        panel.orderFrontRegardless()
    }

    private func scroll(_ event: NSEvent) {
        guard let panel, event.scrollingDeltaY != 0 else { return }
        let delta = event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? 36 : 1)
        let steps = max(-4.0, min(4.0, delta))
        if event.modifierFlags.contains(.control) {
            setOpacity(state.opacity + steps * 0.05)
        } else {
            zoom(to: state.scale * pow(1.1, steps), at: panel.convertPoint(toScreen: event.locationInWindow))
        }
    }

    private func setOpacity(_ value: Double) {
        state.opacity = min(max(value, 0.1), 1)
        panel?.alphaValue = state.opacity
    }

    /// Only the viewport is bounded by the visible screen. A magnified long
    /// screenshot can be panned without losing access to the toolbar.
    private func zoom(to factor: CGFloat?, at anchor: CGPoint? = nil) {
        guard let panel, let canvas, let image else { return }
        let point = anchor ?? CGPoint(x: panel.frame.midX, y: panel.frame.midY - Self.barHeight * 0.5)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? panel.screen ?? NSScreen.main
        else { return }
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let width = CGFloat(image.width) / screen.backingScaleFactor
        let height = CGFloat(image.height) / screen.backingScaleFactor
        let fit = min(visible.width * 0.8 / width, (visible.height - Self.barHeight) * 0.8 / height)
        let initial = min(fit, max(1, min(5, 120 / max(width, height))))
        let scale = min(5, max(min(fit, 0.2), factor ?? initial))
        let size = CGSize(width: width * scale, height: height * scale)
        let frameSize = CGSize(width: min(visible.width, max(Self.minimumSize.width, size.width)),
                               height: min(visible.height, max(Self.minimumSize.height, size.height + Self.barHeight)))
        let viewport = CGSize(width: frameSize.width, height: frameSize.height - Self.barHeight)

        let old = canvas.imageRect.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY)
        let rx = factor == nil ? 0.5 : min(1, max(0, (point.x - old.minX) / old.width))
        let ry = factor == nil ? 0.5 : min(1, max(0, (point.y - old.minY) / old.height))
        let left = point.x - rx * size.width
        let bottom = point.y - ry * size.height
        let x = left - (viewport.width - size.width) * (size.width > viewport.width ? rx : 0.5)
        let y = bottom - (viewport.height - size.height) * (size.height > viewport.height ? ry : 0.5)
        let origin = CGPoint(x: max(visible.minX, min(x, visible.maxX - frameSize.width)),
                             y: max(visible.minY, min(y, visible.maxY - frameSize.height)))
        state.scale = scale
        panel.setFrame(CGRect(origin: origin, size: frameSize), display: false)
        canvas.place(CGRect(x: left - panel.frame.minX, y: bottom - panel.frame.minY,
                            width: size.width, height: size.height))
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ label: String, _ action: Selector) {
            menu.addItem(withTitle: label, action: action, keyEquivalent: "").target = self
        }
        add("识别图中文字", #selector(recognize))
        add("复制图片", #selector(copyImage))
        add("保存图片…", #selector(save))
        menu.addItem(.separator())
        add("适应屏幕", #selector(fitToScreen))
        add("关闭贴图", #selector(remove))
        return menu
    }

    @objc private func recognize() {
        if let image { coordinator?.runVisionOCR(on: image) }
    }

    @objc private func copyImage() {
        if let image { coordinator?.copyImageToClipboard(image, title: title) }
    }

    @objc private func save() {
        if let image { coordinator?.saveImageWithPanel(image) }
    }

    @objc private func fitToScreen() { zoom(to: nil) }

    @objc private func remove() { coordinator?.removePin(id: id) }

    func close() {
        panel?.delegate = nil
        panel?.orderOut(nil)
        canvas?.image = nil
        canvas?.menu = nil
        panel?.contentView = nil
        panel = nil
        image = nil
    }

    func windowWillClose(_ notification: Notification) {
        close()
        remove()
    }
}

private final class PinCanvas: NSView {
    var image: CGImage?
    var onScroll: ((NSEvent) -> Void)?
    var onClose: (() -> Void)?
    private(set) var imageRect: CGRect = .zero

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        context.interpolationQuality = .high
        context.draw(image, in: imageRect)
    }

    func place(_ proposed: CGRect) {
        func offset(_ origin: CGFloat, _ length: CGFloat, _ available: CGFloat) -> CGFloat {
            let gap = available - length
            return gap >= 0 ? gap / 2 : max(gap, min(0, origin))
        }
        imageRect = CGRect(x: offset(proposed.minX, proposed.width, bounds.width),
                           y: offset(proposed.minY, proposed.height, bounds.height),
                           width: proposed.width, height: proposed.height)
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place(imageRect)
    }

    override func scrollWheel(with event: NSEvent) { onScroll?(event) }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onClose?()
        } else if imageRect.width <= bounds.width && imageRect.height <= bounds.height {
            window?.performDrag(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        place(imageRect.offsetBy(dx: event.deltaX, dy: -event.deltaY))
    }
}

@MainActor
private final class PinPanelState: ObservableObject {
    @Published var scale: CGFloat = 1
    @Published var opacity: Double = 1
}

private struct PinToolbar: View {
    let title: String
    @ObservedObject var state: PinPanelState
    let onScale: (CGFloat?) -> Void
    let onOpacity: (Double) -> Void
    let onOCR: () -> Void
    let onCopy: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "pin.fill")
                    .foregroundStyle(.cyan)
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .help("拖动贴图窗口")

            Menu {
                Button("适应屏幕") { onScale(nil) }
                Divider()
                ForEach([25, 50, 75, 100, 125, 150, 200, 400], id: \.self) { value in
                    Button("\(value)%") { onScale(CGFloat(value) / 100) }
                }
            } label: {
                Text(Double(state.scale).formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit()
            }
            .menuStyle(.borderlessButton)
            .frame(width: 58)
            .help("缩放比例")

            Slider(value: Binding(get: { state.opacity }, set: { onOpacity($0) }), in: 0.1...1.0)
                .frame(width: 52)
                .help("不透明度 · ⌃ 滚轮")

            Button(action: onOCR) { Image(systemName: "text.viewfinder").frame(width: 20, height: 24) }
                .help("识别文字")
            Button(action: onCopy) { Image(systemName: "doc.on.doc").frame(width: 20, height: 24) }
                .help("复制原图")
            Button(action: onClose) { Image(systemName: "xmark").frame(width: 20, height: 24) }
                .help("关闭贴图")
        }
        .font(.system(size: 11.5, weight: .medium))
        .buttonStyle(.plain)
        .controlSize(.small)
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.09, green: 0.11, blue: 0.15))
        .preferredColorScheme(.dark)
    }
}
