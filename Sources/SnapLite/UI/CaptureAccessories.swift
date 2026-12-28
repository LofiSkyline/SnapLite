import AppKit

// MARK: - Reusable AppKit Subviews (avoids CoreText variable-font crashes in draw(_:))

@MainActor
final class DimensionBadgeView: NSView {
    private let label: NSTextField

    override init(frame frameRect: NSRect) {
        self.label = NSTextField(labelWithString: "")
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.90).cgColor
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor

        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        label.textColor = .white
        label.lineBreakMode = .byClipping
        label.alignment = .center
        addSubview(label)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(text: String, for selection: CGRect, in containerBounds: CGRect) {
        label.stringValue = text
        label.sizeToFit()
        let badgeW = ceil(label.frame.width) + 20
        let badgeH: CGFloat = 24
        let badgeY = selection.minY > containerBounds.minY + 36 ? selection.minY - 30 : selection.minY + 8
        let badgeX = max(containerBounds.minX + 8, min(selection.minX, containerBounds.maxX - badgeW - 8))
        frame = CGRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)
        label.frame = CGRect(
            x: 10,
            y: floor((badgeH - label.frame.height) / 2),
            width: ceil(label.frame.width),
            height: ceil(label.frame.height)
        )
        isHidden = false
    }
}

@MainActor
final class MagnifierLoupeView: NSView {
    private let lensImageView = NSImageView()
    private let crossH = NSView()
    private let crossV = NSView()
    private let hexLabel = NSTextField(labelWithString: "HEX  #000000")
    private let rgbLabel = NSTextField(labelWithString: "RGB  0, 0, 0")
    private let hintLabel = NSTextField(labelWithString: "拖动框选 · Tab 切换 · C 取色")

    static let cardSize = CGSize(width: 162, height: 178)

    override init(frame frameRect: NSRect) {
        super.init(frame: CGRect(origin: frameRect.origin, size: Self.cardSize))
        wantsLayer = true
        layer?.backgroundColor = NSColor(red: 0.09, green: 0.11, blue: 0.15, alpha: 0.94).cgColor
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

        let lensRect = CGRect(x: 8, y: 8, width: Self.cardSize.width - 16, height: 96)
        lensImageView.frame = lensRect
        lensImageView.wantsLayer = true
        lensImageView.layer?.cornerRadius = 8
        lensImageView.layer?.masksToBounds = true
        lensImageView.layer?.magnificationFilter = .nearest
        lensImageView.imageScaling = .scaleAxesIndependently
        addSubview(lensImageView)

        let crossColor = NSColor(red: 0.49, green: 0.83, blue: 0.99, alpha: 0.9).cgColor
        crossH.frame = CGRect(x: lensRect.minX, y: lensRect.midY, width: lensRect.width, height: 1)
        crossH.wantsLayer = true
        crossH.layer?.backgroundColor = crossColor
        addSubview(crossH)

        crossV.frame = CGRect(x: lensRect.midX, y: lensRect.minY, width: 1, height: lensRect.height)
        crossV.wantsLayer = true
        crossV.layer?.backgroundColor = crossColor
        addSubview(crossV)

        hexLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        hexLabel.textColor = NSColor(red: 0.49, green: 0.83, blue: 0.99, alpha: 1)
        hexLabel.frame = CGRect(x: 12, y: 112, width: Self.cardSize.width - 24, height: 16)
        addSubview(hexLabel)

        rgbLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        rgbLabel.textColor = NSColor.white.withAlphaComponent(0.8)
        rgbLabel.frame = CGRect(x: 12, y: 130, width: Self.cardSize.width - 24, height: 16)
        addSubview(rgbLabel)

        hintLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        hintLabel.textColor = NSColor.white.withAlphaComponent(0.65)
        hintLabel.frame = CGRect(x: 12, y: 151, width: Self.cardSize.width - 24, height: 16)
        addSubview(hintLabel)
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(point: CGPoint, snapshot: DisplaySnapshot, hex: String, rgb: String, in containerBounds: CGRect) {
        var lx = point.x + 22
        var ly = point.y + 22
        if lx + Self.cardSize.width > containerBounds.maxX - 10 { lx = point.x - Self.cardSize.width - 22 }
        if ly + Self.cardSize.height > containerBounds.maxY - 10 { ly = point.y - Self.cardSize.height - 22 }
        frame.origin = CGPoint(x: max(containerBounds.minX, lx), y: max(containerBounds.minY, ly))

        let lensW = Self.cardSize.width - 16
        let lensH: CGFloat = 96
        let sampleRadius: CGFloat = 12
        let scale = snapshot.backingScaleFactor
        let cropRect = CGRect(
            x: (point.x - containerBounds.minX - sampleRadius) * scale,
            y: (point.y - containerBounds.minY - sampleRadius * (lensH / lensW)) * scale,
            width: sampleRadius * 2 * scale,
            height: sampleRadius * 2 * (lensH / lensW) * scale
        ).integral.intersection(CGRect(x: 0, y: 0, width: snapshot.image.width, height: snapshot.image.height))

        if !cropRect.isEmpty, let crop = snapshot.image.cropping(to: cropRect) {
            lensImageView.image = NSImage(cgImage: crop, size: NSSize(width: lensW, height: lensH))
        }
        hexLabel.stringValue = "HEX  \(hex)"
        rgbLabel.stringValue = "RGB  \(rgb)"
        isHidden = false
    }
}

/// Return accepts an edit. Marked input belongs to the Chinese input method first.
@MainActor
final class CaptureTextEditor: NSTextView {
    var commit: (() -> Void)?
    var dismiss: (() -> Void)?
    var singleCharacter = false

    override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 53: dismiss?()
        case 36, 76:
            if !singleCharacter && event.modifierFlags.contains(.shift) {
                insertNewline(nil)
            } else {
                commit?()
            }
        default: super.keyDown(with: event)
        }
    }
}
