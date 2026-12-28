import CoreGraphics
import SnapLiteCore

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

    func invalidate() {
        recognition?.cancel()
        recognition = nil
        rendered = nil
    }

    func image() -> CGImage? {
        guard let rect else { return nil }
        if let rendered { return rendered }
        if raw == nil { raw = desktop.crop(rect) }
        guard let raw else { return nil }
        guard !document.items.isEmpty else { return raw }
        let items = document.items.map { item in
            var copy = item
            copy.points = item.points.map { CodablePoint(x: $0.x - rect.minX, y: $0.y - rect.minY) }
            return copy
        }
        rendered = AnnotationRenderer.render(baseImage: raw, annotations: items, canvasSize: rect.size)
        return rendered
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
