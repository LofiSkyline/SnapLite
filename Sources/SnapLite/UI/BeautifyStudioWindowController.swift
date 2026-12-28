import AppKit
import CoreGraphics
import SnapLiteCore
import SwiftUI

@MainActor
final class BeautifyStudioWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let sourceImage: CGImage
    private weak var coordinator: AppCoordinator?
    private let state = StudioState()

    init(sourceImage: CGImage, coordinator: AppCoordinator) {
        self.sourceImage = sourceImage
        self.coordinator = coordinator
        super.init()
        refreshPreview()
    }

    func show() {
        guard let coordinator else { return }
        let frame = NSRect(x: 0, y: 0, width: 1120, height: 690)
        let w = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.title = "SnapLite Studio"
        w.titlebarAppearsTransparent = true
        w.backgroundColor = NSColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1)
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()

        let view = BeautifyStudioView(
            state: state,
            onSettingsChange: { [weak self] in
                self?.refreshPreview()
            },
            onPin: { [weak self] in
                guard let img = self?.state.renderedImage ?? self?.sourceImage else { return }
                coordinator.pin(image: img, title: "美化成图")
            },
            onSave: { [weak self] in
                guard let img = self?.state.renderedImage ?? self?.sourceImage else { return }
                coordinator.saveImageWithPanel(img)
            },
            onCopy: { [weak self] in
                guard let img = self?.state.renderedImage ?? self?.sourceImage else { return }
                coordinator.copyImageToClipboard(img, title: "美化成图", kind: .screenshot)
            }
        )
        w.contentView = NSHostingView(rootView: view)
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = w
    }

    private func refreshPreview() {
        let img = BeautifyRenderer.render(sourceImage: sourceImage, settings: state.settings)
        state.renderedImage = img
        if let img {
            let estimatedBytes = max(12_000, Int64(img.width * img.height / 18))
            state.estimatedSize = CaptureRecord(title: "", kind: .screenshot, byteSize: estimatedBytes).formattedSize
        }
    }

    func close() {
        window?.close()
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        state.renderedImage = nil
        window?.contentView = nil
        window = nil
        coordinator?.didCloseStudio(self)
    }
}

@MainActor
private final class StudioState: ObservableObject {
    @Published var settings = BeautifySettings()
    @Published var renderedImage: CGImage?
    @Published var estimatedSize: String = "—"
}

private struct BeautifyStudioView: View {
    @ObservedObject var state: StudioState
    let onSettingsChange: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onCopy: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Unified Toolbar matching Screen 3
            HStack(spacing: 12) {
                Spacer().frame(width: 68) // Reserve space for macOS traffic lights
                Text("SnapLite Studio")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.white)

                Spacer()

                Text("美化编辑")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.14)))

                Spacer()

                Text("PNG · ~\(state.estimatedSize)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)))

                Button("Pin", action: onPin)
                    .buttonStyle(.bordered)
                Button("保存 ⌘S", action: onSave)
                    .buttonStyle(.bordered)
                Button("复制 ⌘C", action: onCopy)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            .background(Color(red: 0.13, green: 0.15, blue: 0.19))
            .overlay(Rectangle().frame(height: 1).foregroundColor(.white.opacity(0.08)), alignment: .bottom)

            // Split Canvas + Inspector
            HStack(spacing: 0) {
                // Left Live Preview Canvas
                ZStack {
                    Color(red: 0.07, green: 0.08, blue: 0.10)
                    if let preview = state.renderedImage {
                        Image(decorative: preview, scale: 2.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .padding(34)
                            .shadow(color: .black.opacity(0.55), radius: 28, y: 12)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Right Inspector Sidebar (280px)
                VStack(alignment: .leading, spacing: 20) {
                    // Background presets
                    VStack(alignment: .leading, spacing: 10) {
                        Text("背景风格")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(.white.opacity(0.9))

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            ForEach(BackgroundPreset.allCases) { preset in
                                Button {
                                    state.settings.background = preset
                                    onSettingsChange()
                                } label: {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(presetGradient(preset))
                                        .frame(height: 36)
                                        .overlay(
                                            preset == .transparent
                                                ? Image(systemName: "checkerboard.rectangle").foregroundColor(.white.opacity(0.75))
                                                : nil
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(
                                                    state.settings.background == preset ? Color.accentColor : Color.white.opacity(0.14),
                                                    lineWidth: state.settings.background == preset ? 2.5 : 1
                                                )
                                        )
                                }
                                .buttonStyle(.plain)
                                .help(preset.displayName)
                            }
                        }
                    }

                    Divider().opacity(0.25)

                    // Sliders
                    VStack(alignment: .leading, spacing: 14) {
                        Text("画面参数")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(.white.opacity(0.9))

                        sliderRow("内边距 Padding", value: $state.settings.padding, range: 0...96, unit: "px")
                        sliderRow("圆角 Radius", value: $state.settings.cornerRadius, range: 0...32, unit: "px")
                        sliderRow(
                            "投影强度 Shadow",
                            value: Binding(
                                get: { state.settings.shadowIntensity * 100 },
                                set: { state.settings.shadowIntensity = $0 / 100 }
                            ),
                            range: 0...100,
                            unit: "%"
                        )
                    }

                    Divider().opacity(0.25)

                    // Aspect Ratio
                    VStack(alignment: .leading, spacing: 10) {
                        Text("画幅比例")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(.white.opacity(0.9))

                        HStack(spacing: 6) {
                            ForEach(AspectRatioPreset.allCases) { ratio in
                                Button(ratio.label) {
                                    state.settings.aspectRatio = ratio
                                    onSettingsChange()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: state.settings.aspectRatio == ratio ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(state.settings.aspectRatio == ratio ? Color.accentColor : Color.white.opacity(0.08))
                                )
                                .foregroundColor(.white)
                            }
                        }
                    }

                    Divider().opacity(0.25)

                    // Polish toggles
                    VStack(alignment: .leading, spacing: 12) {
                        Text("润色微调")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(.white.opacity(0.9))

                        Toggle("自动居中平衡", isOn: $state.settings.autoBalance)
                            .onChange(of: state.settings.autoBalance) { _, _ in onSettingsChange() }
                        Toggle("隐私模糊保护", isOn: $state.settings.privacyBlur)
                            .onChange(of: state.settings.privacyBlur) { _, _ in onSettingsChange() }
                    }
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5))

                    Spacer()

                    Button("重置参数") {
                        state.settings = BeautifySettings()
                        onSettingsChange()
                    }
                    .frame(maxWidth: .infinity)
                    .buttonStyle(.bordered)
                }
                .padding(18)
                .frame(width: 280)
                .background(Color(red: 0.12, green: 0.13, blue: 0.17))
                .overlay(Rectangle().frame(width: 1).foregroundColor(.white.opacity(0.08)), alignment: .leading)
            }
        }
        .preferredColorScheme(.dark)
    }

    private func sliderRow(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        unit: String
    ) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.8))
                Spacer()
                Text("\(Int(value.wrappedValue.rounded())) \(unit)")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(.cyan)
            }
            Slider(value: value, in: range)
                .onChange(of: value.wrappedValue) { _, _ in
                    onSettingsChange()
                }
        }
    }

    private func presetGradient(_ preset: BackgroundPreset) -> LinearGradient {
        if preset == .transparent {
            return LinearGradient(colors: [Color.gray.opacity(0.35), Color.gray.opacity(0.2)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        return LinearGradient(
            colors: preset.gradientColors.map { Color(red: $0.red, green: $0.green, blue: $0.blue) },
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}
