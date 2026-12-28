import CoreGraphics
import SnapLiteCore

/// A live drag never edits the document. Recompute from the mouse-down point
/// so a detour past the crop edge cannot accumulate rounding or clipping errors.
struct AnnotationDrag {
    private let original: AnnotationItem
    private let anchor: CGPoint
    private let selection: CGRect
    private(set) var preview: AnnotationItem

    init(_ item: AnnotationItem, at point: CGPoint, in selection: CGRect) {
        original = item
        preview = item
        anchor = point
        self.selection = selection
    }

    mutating func update(to point: CGPoint) {
        let delta = CGSize(width: (point.x - anchor.x).rounded(), height: (point.y - anchor.y).rounded())
        preview = original.translated(by: delta, within: selection)
    }
}

/// Per-selection ownership. Auto-OCR does not touch the pasteboard or history.
/// An explicit request transfers the active job to the result panel.
@MainActor
final class SelectionContent {
    private let desktop: DesktopSnapshot
    private let startOCR: (CGImage) -> OCRJob
    private(set) var rect: CGRect?
    private(set) var document = AnnotationDocument()
    private var raw: CGImage?
    private var rendered: CGImage?
    private var recognition: OCRJob?

    init(desktop: DesktopSnapshot, startOCR: @escaping (CGImage) -> OCRJob = { OCRJob(image: $0) }) {
        self.desktop = desktop
        self.startOCR = startOCR
    }

    func select(_ rect: CGRect?, newSelection: Bool = false) {
        if newSelection { document = AnnotationDocument() }
        guard rect != self.rect || newSelection else { return }
        self.rect = rect
        raw = nil
        invalidate()
    }

    func add(_ item: AnnotationItem) { document.add(item); invalidate() }
    func updateLast(_ item: AnnotationItem) { document.updateLast(item); invalidate() }
    func undo() { if document.undo() { invalidate() } }
    func redo() { if document.redo() { invalidate() } }

    func annotation(at point: CGPoint) -> AnnotationItem? {
        guard let rect, rect.contains(point) else { return nil }
        return document.items.last { $0.contains(point) }
    }

    func commit(_ drag: AnnotationDrag) {
        if document.replace(drag.preview) { invalidate() }
    }

    func invalidate() {
        recognition?.cancel()
        recognition = nil
        rendered = nil
    }

    func image() -> CGImage? {
        if let rendered { return rendered }
        rendered = composite(document.items)
        return rendered
    }

    /// Draw plain vectors directly on the frozen desktop without allocating a
    /// Retina bitmap for every pointer event. Pixel edits need the full composite.
    func drawPreview(_ drag: AnnotationDrag, in context: CGContext) {
        guard let rect, let index = document.items.firstIndex(where: { $0.id == drag.preview.id }) else { return }
        var items = document.items
        items[index] = drag.preview
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        if !AnnotationRenderer.drawVectorPreview(items, in: context), let image = composite(items) {
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        }
    }

    private func composite(_ annotations: [AnnotationItem]) -> CGImage? {
        guard let rect else { return nil }
        if raw == nil { raw = desktop.crop(rect) }
        guard let raw else { return nil }
        guard !annotations.isEmpty else { return raw }
        let items = annotations.map { item in
            var copy = item
            copy.points = item.points.map { CodablePoint(x: $0.x - rect.minX, y: $0.y - rect.minY) }
            return copy
        }
        return AnnotationRenderer.render(baseImage: raw, annotations: items, canvasSize: rect.size)
    }

    @discardableResult
    func recognize() -> OCRJob? {
        if let recognition { return recognition }
        guard let image = image() else { return nil }
        let job = startOCR(image)
        recognition = job
        return job
    }

    func takeRecognition() -> OCRJob? {
        defer { recognition = nil }
        return recognize()
    }
}
