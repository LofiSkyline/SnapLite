import AppKit
import SwiftUI

/// Global AppKit coordinates, including displays to the left of or above the main screen.
enum MenuBarLayout {
    static let preferredWidth: CGFloat = 300
    static let inset: CGFloat = 8

    @MainActor
    static func measure(_ host: NSHostingController<MenuBarPopoverView>, availableWidth: CGFloat) -> CGSize {
        // An offscreen hosting controller can still report the previous menu's
        // height on the first click after a capture. Flush pending layout first.
        host.view.layoutSubtreeIfNeeded()
        let width = min(preferredWidth, max(1, availableWidth - 2 * inset))
        let size = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: size.height)
    }

    static func anchor(button: CGRect, click: CGPoint?, screens: [CGRect], menuBarHeight: CGFloat) -> CGRect? {
        let hasButton = !button.isEmpty && screens.contains { $0.contains(CGPoint(x: button.midX, y: button.midY)) }
        guard let click, let screen = screens.first(where: { $0.contains(click) }) else {
            return hasButton ? button : nil
        }
        if hasButton && button.insetBy(dx: -1, dy: -1).contains(click) { return button }
        // The status item can be mirrored on a second display or its window
        // can still have the old frame immediately after a menu bar reflow.
        let height = max(1, menuBarHeight)
        return CGRect(x: click.x - 0.5, y: screen.maxY - height, width: 1, height: height)
    }

    static func frame(anchor: CGRect, visibleFrame: CGRect, contentSize: CGSize) -> CGRect {
        let top = min(anchor.minY, visibleFrame.maxY) - inset
        let width = min(ceil(contentSize.width), max(0, visibleFrame.width - 2 * inset))
        let height = min(ceil(contentSize.height), max(0, top - visibleFrame.minY - inset))
        let x = max(visibleFrame.minX + inset, min((anchor.midX - width / 2).rounded(), visibleFrame.maxX - inset - width))
        return CGRect(x: x, y: top - height, width: width, height: height)
    }
}

/// A nonactivating menu whose top edge follows the status item. Position it
/// explicitly to avoid AppKit flipping a tall popover off the clicked screen.
@MainActor
final class MenuBarPanel: NSPanel, NSWindowDelegate {
    private let host: NSHostingController<MenuBarPopoverView>
    private weak var button: NSStatusBarButton?
    private var displayFrame: CGRect?
    private var anchor: CGRect?
    private var outsideClick: Any?
    private let movementNotifications = [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                                         NSWindow.didChangeScreenNotification, NSView.frameDidChangeNotification]
    var onDismiss: (() -> Void)?

    init(content: MenuBarPopoverView) {
        host = NSHostingController(rootView: content)
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        title = "SnapLite"
        delegate = self

        host.sizingOptions = []
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 14
        background.layer?.masksToBounds = true
        contentView = background
        host.view.frame = background.bounds
        host.view.autoresizingMask = [.width, .height]
        background.addSubview(host.view)
    }

    override var canBecomeKey: Bool { true }

    private func buttonRect(_ button: NSStatusBarButton) -> CGRect {
        button.window?.convertToScreen(button.convert(button.bounds, to: nil)) ?? .zero
    }

    func present(from button: NSStatusBarButton) {
        guard !isVisible else { return }
        let screens = NSScreen.screens
        let pointer = NSEvent.mouseLocation
        let barHeight = NSStatusBar.system.thickness
        // Keyboard menu navigation must not open the panel on a different
        // display just because the mouse happens to be parked there.
        let inBar = screens.contains {
            $0.frame.contains(pointer) && $0.frame.maxY - pointer.y <= max(barHeight, $0.safeAreaInsets.top) + 2
        }
        let click = inBar && NSApp.currentEvent?.type != .keyDown ? pointer : nil
        guard let anchor = MenuBarLayout.anchor(button: buttonRect(button), click: click,
                                                screens: screens.map(\.frame), menuBarHeight: barHeight),
              let screen = screens.first(where: { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) })
        else { onDismiss?(); return }

        self.button = button
        self.anchor = anchor
        displayFrame = screen.frame
        layoutMenu(on: screen)
        let center = NotificationCenter.default
        button.postsFrameChangedNotifications = true
        for name in movementNotifications {
            let source: AnyObject? = name == NSView.frameDidChangeNotification ? button : button.window
            guard let source else { continue }
            center.addObserver(self, selector: #selector(anchorChanged(_:)), name: name, object: source)
        }
        center.addObserver(self, selector: #selector(environmentChanged(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(environmentChanged(_:)), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil
        )
        makeKeyAndOrderFront(nil)
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in self?.dismiss()
        }
    }

    private func layoutMenu(on screen: NSScreen) {
        guard let anchor else { return }
        let visible = screen.visibleFrame
        let measured = MenuBarLayout.measure(host, availableWidth: visible.width)
        let target = MenuBarLayout.frame(anchor: anchor, visibleFrame: visible, contentSize: measured)
        if target != frame { setFrame(target, display: true) }
    }

    func refreshSize() {
        guard let screen = NSScreen.screens.first(where: { $0.frame == displayFrame }) else { return }
        layoutMenu(on: screen)
    }

    @objc private func anchorChanged(_ notification: Notification) {
        guard let button, let screen = NSScreen.screens.first(where: { $0.frame == displayFrame }) else { return }
        let updated = buttonRect(button)
        guard !updated.isEmpty, screen.frame.contains(CGPoint(x: updated.midX, y: updated.midY)) else { return }
        anchor = updated
        layoutMenu(on: screen)
    }

    @objc private func environmentChanged(_ notification: Notification) { dismiss() }

    func dismiss() {
        guard anchor != nil else { return }
        let center = NotificationCenter.default
        for name in movementNotifications {
            center.removeObserver(self, name: name, object: nil)
        }
        center.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        button = nil
        displayFrame = nil
        anchor = nil
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
        orderOut(nil)
        onDismiss?()
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    func windowDidResignKey(_ notification: Notification) {
        dismiss()
    }
}
