import SwiftUI
import SnapLiteCore

enum OverlayTool: Equatable {
    case move
    case annotate(AnnotationTool)
}

@MainActor
final class OverlayToolbarState: ObservableObject {
    @Published var activeTool: OverlayTool?
    @Published var color: RGBAColor = .red
    @Published var lineWidth: Double = 3
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var hasEditableAnnotations = false
    @Published var characterHint = ""
}

struct OverlayToolbarView: View {
    @ObservedObject var state: OverlayToolbarState
    let onTool: (OverlayTool) -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onOCR: () -> Void
    let onScroll: () -> Void
    let onRecord: () -> Void
    let onBeautify: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onCopy: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 3) {
                if state.hasEditableAnnotations {
                    Button { onTool(.move) } label: {
                        Image(systemName: "hand.raised")
                            .frame(width: 29, height: 29)
                            .background(state.activeTool == .move ? Color.blue : Color.clear, in: .rect(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("编辑批注")
                    .help("连续编辑批注 (H) · 也可直接拖动批注")
                }
                ForEach(AnnotationTool.allCases) { tool in
                    Button { onTool(.annotate(tool)) } label: {
                        Group {
                            if tool == .replaceCharacter {
                                Text("改字").font(.system(size: 12, weight: .medium))
                            } else {
                                Image(systemName: tool.symbolName)
                            }
                        }
                        .frame(width: tool == .replaceCharacter ? 41 : 29, height: 29)
                        .background(state.activeTool == .annotate(tool) ? Color.blue : Color.clear, in: .rect(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(tool.displayName)
                    .help(tool == .replaceCharacter ? "单字修改 (E)" : tool.displayName)
                }
                separator
                command("OCR", help: "文字识别 (⌘O)", action: onOCR)
                command("长截图", help: "连续长截图", action: onScroll)
                command("录屏", help: "录制 MP4 或 GIF", action: onRecord)
                command("美化", help: "打开美化编辑器", action: onBeautify)
                separator
                icon("pin", help: "悬浮贴图 (⌘P)", action: onPin)
                icon("square.and.arrow.down", help: "保存 (⌘S)", action: onSave)
                icon("xmark", help: "退出截屏 (Esc)", action: onCancel)
                Button(action: onCopy) {
                    Text("复制 ↩")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12).frame(height: 29)
                        .background(Color.blue, in: .rect(cornerRadius: 7))
                }
                .help("复制选区 (Return 或 ⌘C)")
            }
            .padding(7)
            .background(surface)

            if state.activeTool != nil || state.canUndo || state.canRedo {
                HStack(spacing: 9) {
                    if state.activeTool == .move {
                        Text("拖动批注 · 角点缩放 · 圆柄旋转 · ⌫ 删除")
                            .font(.system(size: 12))
                        separator
                    } else if state.activeTool == .annotate(.replaceCharacter) {
                        Text(state.characterHint)
                            .font(.system(size: 12))
                            .frame(width: 254, alignment: .leading)
                        separator
                    } else if state.activeTool != nil {
                        ForEach(RGBAColor.swatches + [.white], id: \.self) { swatch in
                            Button { state.color = swatch } label: {
                                Circle().fill(Color(cgColor: swatch.cgColor))
                                    .frame(width: 16, height: 16)
                                    .overlay(Circle().stroke(state.color == swatch ? Color.white : .clear, lineWidth: 2).padding(-2))
                            }
                            .accessibilityLabel(swatch.hexString)
                        }
                        separator
                        ForEach([2.0, 3.0, 5.0], id: \.self) { width in
                            Button { state.lineWidth = width } label: {
                                Circle().fill(.white).frame(width: width * 2.2, height: width * 2.2)
                                    .frame(width: 21, height: 21)
                                    .background(.white.opacity(state.lineWidth == width ? 0.23 : 0), in: .rect(cornerRadius: 5))
                            }
                            .accessibilityLabel("线宽 \(Int(width))")
                        }
                        separator
                    }
                    icon("arrow.uturn.backward", help: "撤销 (⌘Z)", action: onUndo).disabled(!state.canUndo)
                    icon("arrow.uturn.forward", help: "重做 (⇧⌘Z)", action: onRedo).disabled(!state.canRedo)
                }
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(surface)
            }
        }
        .fixedSize()
        .buttonStyle(.plain)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }

    private var separator: some View { Divider().frame(height: 18).padding(.horizontal, 3) }

    private var surface: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(Color(red: 0.10, green: 0.11, blue: 0.14).opacity(0.96))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.18)))
    }

    private func command(_ label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 7).frame(height: 28)
                .background(.white.opacity(0.085), in: .rect(cornerRadius: 6))
        }
        .help(help)
    }

    private func icon(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .help(help)
        .accessibilityLabel(help)
    }
}
