import AppKit
import Carbon

enum GlobalHotKeyAction: UInt32, CaseIterable, Sendable, Hashable {
    case capture = 1
    case ocr = 2
    case scrollCapture = 3
    case recordRegion = 4
    case pinClipboard = 5
    case fullScreen = 6

    var title: String {
        switch self {
        case .capture: "区域截图与批注"
        case .fullScreen: "截取所有屏幕"
        case .ocr: "文字识别 OCR"
        case .scrollCapture: "连续长截图"
        case .recordRegion: "框选录屏 / GIF"
        case .pinClipboard: "剪贴板贴图"
        }
    }

    var symbolName: String {
        switch self {
        case .capture: "camera.viewfinder"
        case .fullScreen: "display.2"
        case .ocr: "text.viewfinder"
        case .scrollCapture: "scroll"
        case .recordRegion: "record.circle"
        case .pinClipboard: "pin"
        }
    }

    var defaultShortcut: HotKeyShortcut {
        let key = switch self {
        case .capture: kVK_ANSI_1
        case .fullScreen: kVK_ANSI_2
        case .ocr: kVK_ANSI_O
        case .scrollCapture: kVK_ANSI_S
        case .recordRegion: kVK_ANSI_R
        case .pinClipboard: kVK_ANSI_P
        }
        return HotKeyShortcut(keyCode: UInt32(key), modifiers: UInt32(cmdKey | shiftKey))
    }
}

/// A physical key and Carbon modifiers, independent of the active input method.
struct HotKeyShortcut: Hashable, Codable, Sendable {
    let keyCode: UInt32
    let modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(event: NSEvent) {
        let flags = event.modifierFlags
        var mask = 0
        if flags.contains(.control) { mask |= controlKey }
        if flags.contains(.option) { mask |= optionKey }
        if flags.contains(.shift) { mask |= shiftKey }
        if flags.contains(.command) { mask |= cmdKey }
        // AppKit includes .function on arrows and F-keys even without holding Fn.
        if flags.contains(.function), !Self.extendedKeys.contains(Int(event.keyCode)) {
            mask |= kEventKeyModifierFnMask
        }
        self.init(keyCode: UInt32(event.keyCode), modifiers: UInt32(mask))
    }

    var label: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + (Self.names[Int(keyCode)] ?? "?")
    }

    var validationError: String? {
        let key = Int(keyCode)
        guard Self.names[key] != nil else { return "暂不支持这个按键，请换一个键。" }
        let required = UInt32(cmdKey | optionKey | controlKey)
        guard modifiers & ~(required | UInt32(shiftKey)) == 0 else {
            return "仅支持 ⌘、⌥、⌃ 和 ⇧ 作为修饰键。"
        }
        guard modifiers & required != 0 || Self.functionKeys.contains(key) else {
            return "请同时按住 ⌘、⌥ 或 ⌃，也可以单独使用 F1–F20。"
        }
        if (modifiers == UInt32(cmdKey) && Self.commonCommandKeys.contains(key)) ||
            (modifiers == UInt32(cmdKey | shiftKey) && key == kVK_ANSI_Z) {
            return "该组合用于常用操作，请换一个快捷键。"
        }
        return nil
    }

    private static let commonCommandKeys = [
        kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z, kVK_ANSI_S,
        kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_H, kVK_ANSI_M, kVK_Tab
    ]
    private static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]
    private static let extendedKeys = functionKeys + [
        kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
        kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete
    ]
    private static let names: [Int: String] = {
        var names = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
            kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
            kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
            kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
            kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8",
            kVK_ANSI_9: "9", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
            kVK_ANSI_Grave: "`", kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_Backslash: "\\",
            kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]", kVK_ANSI_Quote: "'", kVK_ANSI_Semicolon: ";",
            kVK_Space: "空格", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_ANSI_KeypadDecimal: "小键盘.", kVK_ANSI_KeypadMultiply: "小键盘*",
            kVK_ANSI_KeypadDivide: "小键盘/", kVK_ANSI_KeypadPlus: "小键盘+",
            kVK_ANSI_KeypadMinus: "小键盘-", kVK_ANSI_KeypadEnter: "小键盘↩"
        ]
        for (i, code) in functionKeys.enumerated() { names[code] = "F\(i + 1)" }
        let digits = [
            kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
            kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9
        ]
        for (i, code) in digits.enumerated() { names[code] = "小键盘\(i)" }
        return names
    }()
}
