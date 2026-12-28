import AppKit
import Carbon
import SwiftUI

@MainActor
final class HotKeySettingsWindow: NSObject, NSWindowDelegate {
    private let editor = HotKeyEditor(manager: .shared)
    private var window: NSWindow?
    private var monitor: Any?

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let window = NSWindow(
            contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.title = "SnapLite 快捷键设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let view = HotKeySettingsView(manager: .shared, editor: editor) { [weak window] in
            window?.performClose(nil)
        }
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.center()
        self.window = window
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true, self.editor.recording != nil else { return event }
            if !event.isARepeat { self.editor.receive(HotKeyShortcut(event: event)) }
            return nil
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        editor.cancel()
    }

    func windowWillClose(_ notification: Notification) {
        editor.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window = nil
    }
}

@MainActor
final class HotKeyEditor: ObservableObject {
    @Published private(set) var recording: GlobalHotKeyAction?
    @Published private(set) var error: String?
    private let manager: HotKeyManager
    private var pending: HotKeyShortcut?
    private var timeout: Task<Void, Never>?

    init(manager: HotKeyManager) {
        self.manager = manager
    }

    func toggle(_ action: GlobalHotKeyAction) {
        let stop = recording == action
        cancel()
        if stop { return }
        recording = action
        manager.recordingHandler = { [weak self] shortcut in self?.receive(shortcut) }
    }

    func cancel() {
        abandonTrial()
        recording = nil
        manager.recordingHandler = nil
        error = nil
    }

    func receive(_ shortcut: HotKeyShortcut) {
        guard let action = recording else { return }
        // A local NSEvent is not evidence of global delivery.
        if pending == shortcut { return }
        abandonTrial()
        if shortcut.keyCode == kVK_Escape {
            cancel()
        } else if shortcut.modifiers == 0 && (shortcut.keyCode == kVK_Delete || shortcut.keyCode == kVK_ForwardDelete) {
            clear(action)
        } else {
            do {
                try manager.setShortcut(shortcut, for: action)
                cancel()
            } catch HotKeyRegistrationError.occupied {
                verifySharing(shortcut, for: action)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func verifySharing(_ shortcut: HotKeyShortcut, for action: GlobalHotKeyAction) {
        do {
            try manager.trySharing(shortcut) { [weak self] in
                guard let self, self.recording == action, self.pending == shortcut else { return }
                do {
                    try self.manager.setShortcut(shortcut, for: action, verified: true)
                    self.cancel()
                } catch {
                    self.abandonTrial()
                    self.error = error.localizedDescription
                }
            }
            pending = shortcut
            error = "\(shortcut.label) 已有注册。再按一次验证共享，其他应用也可能响应。按 Esc 取消。"
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard let self, !Task.isCancelled else { return }
                self.abandonTrial()
                self.error = "未收到 \(shortcut.label) 的全局按键，已保留原设置。"
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func abandonTrial() {
        timeout?.cancel()
        timeout = nil
        pending = nil
        manager.cancelTrial()
    }

    func clear(_ action: GlobalHotKeyAction) {
        cancel()
        do { try manager.setShortcut(nil, for: action) }
        catch { self.error = error.localizedDescription }
    }

    func reset() {
        cancel()
        do { try manager.restoreDefaults() }
        catch { self.error = error.localizedDescription }
    }
}

struct HotKeySettingsView: View {
    @ObservedObject var manager: HotKeyManager
    @ObservedObject var editor: HotKeyEditor
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("点击右侧的快捷键，再按下新组合。修改后立即生效。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(GlobalHotKeyAction.allCases, id: \.self) { action in
                    if action != .capture { Divider().padding(.leading, 44) }
                    row(action)
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
            Text(hint)
                .font(.system(size: 12))
                .foregroundStyle(editor.error == nil && manager.unavailable.isEmpty ? Color.secondary : Color.orange)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("恢复默认", action: editor.reset)
                Spacer()
                Button("完成", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private var hint: String {
        if let error = editor.error { return error }
        if editor.recording != nil { return "按 Esc 取消录入，按 Delete 停用这项快捷键。" }
        if !manager.unavailable.isEmpty { return "带警告标记的快捷键未能启用，请换一个组合。" }
        return "可组合使用 ⌃、⌥、⇧、⌘，或单独按 F1–F20。停用快捷键后，仍可从菜单栏使用该功能。"
    }

    private func row(_ action: GlobalHotKeyAction) -> some View {
        let editing = editor.recording == action
        let shortcut = manager.shortcuts[action]
        return HStack(spacing: 10) {
            Image(systemName: action.symbolName)
                .foregroundStyle(Color.accentColor)
                .frame(width: 20)
            Text(action.title)
            Spacer()
            if manager.unavailable.contains(action) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("快捷键未能启用")
            } else if manager.sharedActions.contains(action) {
                Text("共享")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("已验证共享注册。其他应用也可能响应这个快捷键。")
            }
            Button { editor.toggle(action) } label: {
                Text(editing ? "按下快捷键…" : shortcut?.label ?? "未设置")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(editing ? Color.accentColor : (shortcut == nil ? .secondary : .primary))
                    .frame(width: 112, height: 28)
                    .background(editing ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.055),
                                in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(editing ? Color.accentColor : .clear, lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("设置\(action.title)快捷键")
            .accessibilityValue(editing ? "正在录入" : shortcut?.label ?? "未设置")
            Button { editor.clear(action) } label: {
                Image(systemName: "xmark.circle.fill").frame(width: 18, height: 24)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(shortcut == nil)
            .help("停用\(action.title)快捷键")
            .accessibilityLabel("停用\(action.title)快捷键")
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
    }
}
