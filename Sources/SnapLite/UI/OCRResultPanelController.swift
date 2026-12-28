import AppKit
import SwiftUI

@MainActor
final class OCRResultPanelController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private let job: OCRJob
    private weak var coordinator: AppCoordinator?
    private let state = OCRResultState()
    private var observation: Task<Void, Never>?

    init(job: OCRJob, coordinator: AppCoordinator) {
        self.job = job
        self.coordinator = coordinator
    }

    func show() {
        guard observation == nil else { return }
        let p = OCRPanel(contentRect: NSRect(x: 0, y: 0, width: 820, height: 450),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        p.title = "文字识别"
        p.titlebarAppearsTransparent = true
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.delegate = self
        p.contentMinSize = NSSize(width: 650, height: 310)
        p.center()
        let view = OCRResultView(
            image: job.image, state: state,
            onCopy: { [weak self] in self?.copyText() },
            onPin: { [weak self] in
                guard let self else { return }
                coordinator?.pin(image: job.image, title: "OCR 原图")
            },
            onClose: { [weak self] in self?.close() }
        )
        p.contentView = NSHostingView(rootView: view)
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)

        // The automatic selection job never touches the pasteboard. Only the
        // currently presented window may copy, and only if nothing newer was copied.
        let initialChangeCount = NSPasteboard.general.changeCount
        observation = Task { [weak self, job] in
            do {
                let result = try await job.result()
                guard let self, !Task.isCancelled, panel != nil else { return }
                state.display(result)
                guard !result.text.isEmpty else { return }
                coordinator?.recordOCR(text: result.text)
                if NSPasteboard.general.changeCount == initialChangeCount {
                    copyText()
                }
            } catch {
                guard let self, !Task.isCancelled, panel != nil else { return }
                state.error = error is CancellationError ? "已取消识别" : "识别失败，\(error.localizedDescription)"
            }
        }
    }

    private func copyText() {
        guard let coordinator, !state.text.isEmpty else { return }
        coordinator.copyTextToClipboard(state.text)
        state.copied = true
        coordinator.showToast("已复制文字（\(state.text.count) 字）")
    }

    func close() {
        panel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        observation?.cancel()
        job.cancel()
        panel?.contentView = nil
        panel = nil
        coordinator?.didCloseOCR(self)
    }
}

// This menu-bar app has no Edit menu to route standard text commands.
private final class OCRPanel: NSPanel {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let editor = firstResponder as? NSTextView,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": editor.selectAll(nil)
            case "c": editor.copy(nil)
            case "v": editor.pasteAsPlainText(nil)
            case "x": editor.cut(nil)
            case "z": editor.undoManager?.undo()
            case "w": performClose(nil)
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class OCRResultState: ObservableObject {
    @Published private(set) var result: OCRResult?
    @Published private(set) var text = ""
    @Published var error: String?
    @Published var copied = false
    @Published var showBoxes = true
    @Published var actualSize = false
    @Published var mergeLines = false { didSet { format() } }
    @Published var cleanSpaces = false { didSet { format() } }
    private var source = ""

    func display(_ result: OCRResult) {
        self.result = result
        source = result.text
        error = source.isEmpty ? "未检测到可识别的文字" : nil
        format()
    }

    func edit(_ value: String) {
        guard value != text else { return }
        // Edits become the new baseline. Toggling a filter later must not
        // replace the user's corrections with the original OCR output.
        source = value
        if mergeLines { mergeLines = false }
        if cleanSpaces { cleanSpaces = false }
        text = value
        copied = false
    }

    private func format() {
        var value = source
        if mergeLines {
            let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            value = ""
            for (index, line) in lines.enumerated() {
                let part = line.trimmingCharacters(in: .whitespaces)
                if index > 0 {
                    if let last = value.last, let first = part.first, !"。！？.!?\n".contains(last) {
                        let joinsHan = last.unicodeScalars.first?.properties.isIdeographic == true &&
                            first.unicodeScalars.first?.properties.isIdeographic == true
                        if !joinsHan && !"，、；：“（".contains(last) { value.append(" ") }
                    } else {
                        value.append("\n")
                    }
                }
                value += part
            }
        }
        if cleanSpaces {
            value = value.replacingOccurrences(
                of: #"(?<=\p{Han})\h+(?=\p{Han})"#, with: "", options: .regularExpression
            )
        }
        if text != value {
            text = value
            copied = false
        }
    }
}

struct OCRResultView: View {
    let image: CGImage
    @ObservedObject var state: OCRResultState
    let onCopy: () -> Void
    let onPin: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack {
                        Label("原图", systemImage: "photo")
                            .fontWeight(.medium)
                        Spacer()
                        Toggle("文字框", isOn: $state.showBoxes)
                            .disabled(state.result?.lines.isEmpty != false)
                        Button(state.actualSize ? "适应窗口" : "原始大小") { state.actualSize.toggle() }
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    Divider()
                    preview
                }
                .frame(maxWidth: .infinity)
                Divider()
                VStack(spacing: 0) {
                    HStack {
                        Label("识别结果", systemImage: "text.alignleft")
                            .fontWeight(.medium)
                        Spacer()
                        Toggle("合并断行", isOn: $state.mergeLines)
                        Toggle("去中文空格", isOn: $state.cleanSpaces)
                    }
                    .disabled(state.result == nil || state.error != nil)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    Divider()
                    recognition
                }
                .frame(maxWidth: .infinity)
            }
            .font(.system(size: 12.5))
            .toggleStyle(.checkbox)
            .controlSize(.small)

            Divider()
            HStack(spacing: 12) {
                Text("Apple Vision")
                    .foregroundStyle(.secondary)
                if let result = state.result {
                    Text("\(state.text.count) 字 · \(result.durationMs) ms")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if state.copied {
                    Label("已复制", systemImage: "checkmark")
                        .foregroundStyle(.green)
                }
                Button(action: onPin) { Label("贴原图", systemImage: "pin") }
                Button("复制全部", action: onCopy)
                    .buttonStyle(.borderedProminent)
                    .disabled(state.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 14)
            .frame(height: 50)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 650, minHeight: 310)
        .onExitCommand(perform: onClose)
    }

    private var preview: some View {
        GeometryReader { area in
            let width = CGFloat(image.width)
            let height = CGFloat(image.height)
            let fit = min((area.size.width - 28) / width, (area.size.height - 28) / height)
            let scale = state.actualSize ? 1 : min(2, max(0, fit))
            ScrollView([.horizontal, .vertical]) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: width * scale, height: height * scale)
                    .overlay {
                        if state.showBoxes, let lines = state.result?.lines {
                            Canvas { context, _ in
                                for line in lines where !line.bounds.isEmpty {
                                    let rect = line.bounds.applying(CGAffineTransform(scaleX: scale, y: scale))
                                    let path = Path(roundedRect: rect, cornerRadius: 1.5)
                                    context.fill(path, with: .color(.blue.opacity(0.08)))
                                    context.stroke(path, with: .color(.blue.opacity(0.85)), lineWidth: 1)
                                }
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .shadow(color: .black.opacity(0.13), radius: 3, y: 1)
                    .padding(14)
                    .frame(minWidth: area.size.width, minHeight: area.size.height)
            }
            .background(Color(nsColor: .underPageBackgroundColor))
        }
    }

    private var recognition: some View {
        ZStack {
            Color(nsColor: .textBackgroundColor)
            if let error = state.error {
                Text(error)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(16)
            } else if state.result == nil {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在离线识别…")
                }
                .foregroundStyle(.secondary)
            } else {
                TextEditor(text: Binding(get: { state.text }, set: { state.edit($0) }))
                    .font(.system(size: 14))
                    .lineSpacing(4)
                    .scrollContentBackground(.hidden)
                    .padding(10)
            }
        }
    }
}
