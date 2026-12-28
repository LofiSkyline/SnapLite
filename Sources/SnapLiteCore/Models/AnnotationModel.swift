import CoreGraphics
import Foundation

// MARK: - Colors

public struct RGBAColor: Codable, Sendable, Equatable, Hashable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init(hex: UInt32, alpha: Double = 1.0) {
        self.red = Double((hex >> 16) & 0xFF) / 255.0
        self.green = Double((hex >> 8) & 0xFF) / 255.0
        self.blue = Double(hex & 0xFF) / 255.0
        self.alpha = alpha
    }

    public var cgColor: CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    public var hexString: String {
        let r = Int((min(max(red, 0), 1) * 255).rounded())
        let g = Int((min(max(green, 0), 1) * 255).rounded())
        let b = Int((min(max(blue, 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    public var rgbString: String {
        let r = Int((min(max(red, 0), 1) * 255).rounded())
        let g = Int((min(max(green, 0), 1) * 255).rounded())
        let b = Int((min(max(blue, 0), 1) * 255).rounded())
        return "\(r), \(g), \(b)"
    }

    public func withAlpha(_ newAlpha: Double) -> RGBAColor {
        RGBAColor(red: red, green: green, blue: blue, alpha: newAlpha)
    }

    // Curated macOS accent swatches matching Screen 1 prototype
    public static let red = RGBAColor(hex: 0xFF453A)
    public static let orange = RGBAColor(hex: 0xFF9F0A)
    public static let yellow = RGBAColor(hex: 0xFFD60A)
    public static let green = RGBAColor(hex: 0x30D158)
    public static let blue = RGBAColor(hex: 0x0A84FF)
    public static let purple = RGBAColor(hex: 0xBF5AF2)
    public static let white = RGBAColor(hex: 0xFFFFFF)

    public static let swatches: [RGBAColor] = [.red, .orange, .yellow, .green, .blue, .purple]
}

// MARK: - Annotation Tools & Document

public enum AnnotationTool: String, Codable, Sendable, CaseIterable, Identifiable {
    case rect
    case ellipse
    case arrow
    case pen
    case text
    case replaceCharacter
    case step
    case mosaic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rect: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .pen: return "画笔"
        case .text: return "文字"
        case .replaceCharacter: return "单字修改"
        case .step: return "序号"
        case .mosaic: return "马赛克"
        }
    }

    public var symbolName: String {
        switch self {
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .pen: return "pencil.tip"
        case .text: return "textformat"
        case .replaceCharacter: return "character.cursor.ibeam"
        case .step: return "1.circle"
        case .mosaic: return "checkerboard.rectangle"
        }
    }
}

public struct CodablePoint: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double

    public init(_ point: CGPoint) {
        self.x = Double(point.x)
        self.y = Double(point.y)
    }

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

public struct CodableRect: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(_ rect: CGRect) {
        let std = rect.standardized
        self.x = Double(std.origin.x)
        self.y = Double(std.origin.y)
        self.width = Double(std.size.width)
        self.height = Double(std.size.height)
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height).standardized
    }
}

public struct AnnotationItem: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var tool: AnnotationTool
    public var color: RGBAColor
    public var lineWidth: Double
    public var points: [CodablePoint]
    public var text: String?
    /// For matching the original glyph's baseline and size during replacement.
    public var originalText: String?
    public var stepNumber: Int?

    // Omit identity values so annotations encoded before transforms still decode
    // unchanged. A character replacement always belongs to its original pixels.
    private var storedScale: CGFloat?
    private var storedRotation: CGFloat?

    private enum CodingKeys: String, CodingKey {
        case id, tool, color, lineWidth, points, text, originalText, stepNumber
        case storedScale = "scale", storedRotation = "rotation"
    }

    public var scale: CGFloat {
        get {
            guard tool != .replaceCharacter, let storedScale, storedScale.isFinite, storedScale > 0 else { return 1 }
            return storedScale
        }
        set {
            storedScale = tool != .replaceCharacter && newValue.isFinite && newValue > 0 && newValue != 1 ? newValue : nil
        }
    }

    /// Radians clockwise in the top-left coordinate system of the capture.
    public var rotation: CGFloat {
        get {
            guard tool != .replaceCharacter, let storedRotation, storedRotation.isFinite else { return 0 }
            return storedRotation
        }
        set {
            storedRotation = tool != .replaceCharacter && newValue.isFinite && newValue != 0 ? newValue : nil
        }
    }

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        color: RGBAColor,
        lineWidth: Double,
        points: [CodablePoint],
        text: String? = nil,
        originalText: String? = nil,
        stepNumber: Int? = nil,
        scale: CGFloat = 1,
        rotation: CGFloat = 0
    ) {
        self.id = id
        self.tool = tool
        self.color = color
        self.lineWidth = lineWidth
        self.points = points
        self.text = text
        self.originalText = originalText
        self.stepNumber = stepNumber
        self.scale = scale
        self.rotation = rotation
    }

    public var boundingRect: CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: max(maxX - minX, 0), height: max(maxY - minY, 0))
    }
}

public struct AnnotationDocument: Sendable, Equatable {
    public private(set) var items: [AnnotationItem]
    private var undoStack: [[AnnotationItem]] = []
    private var redoStack: [[AnnotationItem]] = []

    public init(items: [AnnotationItem] = []) {
        self.items = items
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public var nextStepNumber: Int {
        let maxStep = items.compactMap(\.stepNumber).max() ?? 0
        return maxStep + 1
    }

    public mutating func add(_ item: AnnotationItem) {
        undoStack.append(items)
        redoStack.removeAll()
        var mutable = item
        if mutable.tool == .step, mutable.stepNumber == nil {
            mutable.stepNumber = nextStepNumber
        }
        items.append(mutable)
    }

    public mutating func updateLast(_ item: AnnotationItem) {
        guard !items.isEmpty else { return }
        items[items.count - 1] = item
    }

    /// A drag is one edit, even when the target is below newer annotations.
    @discardableResult
    public mutating func replace(_ item: AnnotationItem) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == item.id }),
              items[index] != item else { return false }
        undoStack.append(items)
        redoStack.removeAll()
        items[index] = item
        return true
    }

    @discardableResult
    public mutating func remove(id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        undoStack.append(items)
        redoStack.removeAll()
        items.remove(at: index)
        return true
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(items)
        items = previous
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(items)
        items = next
        return true
    }

    public mutating func clear() {
        guard !items.isEmpty else { return }
        undoStack.append(items)
        redoStack.removeAll()
        items.removeAll()
    }
}

// MARK: - Beautify Studio Models

public enum BackgroundPreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case sonomaIndigo
    case sunsetPink
    case mintOcean
    case midnightSlate
    case peachLavender
    case transparent

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sonomaIndigo: return "极光紫蓝"
        case .sunsetPink: return "落日绯红"
        case .mintOcean: return "薄荷海洋"
        case .midnightSlate: return "午夜岩灰"
        case .peachLavender: return "暖桃薰衣草"
        case .transparent: return "透明"
        }
    }

    public var gradientColors: [RGBAColor] {
        switch self {
        case .sonomaIndigo:
            return [RGBAColor(hex: 0x4F46E5), RGBAColor(hex: 0x9333EA), RGBAColor(hex: 0x06B6D4)]
        case .sunsetPink:
            return [RGBAColor(hex: 0xF97316), RGBAColor(hex: 0xEC4899), RGBAColor(hex: 0x8B5CF6)]
        case .mintOcean:
            return [RGBAColor(hex: 0x0EA5E9), RGBAColor(hex: 0x10B981), RGBAColor(hex: 0x059669)]
        case .midnightSlate:
            return [RGBAColor(hex: 0x1E293B), RGBAColor(hex: 0x0F172A), RGBAColor(hex: 0x020617)]
        case .peachLavender:
            return [RGBAColor(hex: 0xFDE68A), RGBAColor(hex: 0xFCA5A5), RGBAColor(hex: 0xC4B5FD)]
        case .transparent:
            return []
        }
    }
}

public enum AspectRatioPreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto
    case ratio16x9
    case ratio4x3
    case square

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return "自动"
        case .ratio16x9: return "16:9"
        case .ratio4x3: return "4:3"
        case .square: return "1:1"
        }
    }

    public var ratio: Double? {
        switch self {
        case .auto: return nil
        case .ratio16x9: return 16.0 / 9.0
        case .ratio4x3: return 4.0 / 3.0
        case .square: return 1.0
        }
    }
}

public struct BeautifySettings: Codable, Sendable, Equatable {
    public var background: BackgroundPreset
    public var padding: Double
    public var cornerRadius: Double
    public var shadowIntensity: Double
    public var aspectRatio: AspectRatioPreset
    public var autoBalance: Bool
    public var privacyBlur: Bool

    public init(
        background: BackgroundPreset = .sonomaIndigo,
        padding: Double = 44,
        cornerRadius: Double = 14,
        shadowIntensity: Double = 0.58,
        aspectRatio: AspectRatioPreset = .auto,
        autoBalance: Bool = true,
        privacyBlur: Bool = false
    ) {
        self.background = background
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadowIntensity = shadowIntensity
        self.aspectRatio = aspectRatio
        self.autoBalance = autoBalance
        self.privacyBlur = privacyBlur
    }
}

// MARK: - Capture History

public enum CaptureKind: String, Codable, Sendable {
    case screenshot
    case ocr
    case scroll
    case recording
    case gif
}

public struct CaptureRecord: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var title: String
    public var kind: CaptureKind
    public var byteSize: Int64
    public var timestamp: Date
    public var fileURL: URL?
    public var ocrText: String?

    public init(
        id: UUID = UUID(),
        title: String,
        kind: CaptureKind,
        byteSize: Int64,
        timestamp: Date = Date(),
        fileURL: URL? = nil,
        ocrText: String? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.byteSize = byteSize
        self.timestamp = timestamp
        self.fileURL = fileURL
        self.ocrText = ocrText
    }

    public var formattedSize: String {
        if byteSize >= 1_048_576 {
            return String(format: "%.1f MB", Double(byteSize) / 1_048_576.0)
        } else {
            return String(format: "%.0f KB", max(1.0, Double(byteSize) / 1024.0))
        }
    }
}
