import AppKit
import SnapLiteCore
import SwiftUI

/// A single editing session with an independent, native-resolution window per display.
/// All views use a shared flipped coordinate system in desktop points.
@MainActor
final class CaptureOverlayWindowController: NSObject {
    private let desktop: DesktopSnapshot
    private let initialMode: CaptureLaunchMode
    private weak var coordinator: AppCoordinator?
    private let content: SelectionContent
    private var windows: [NSWindow] = []
    private var canvases: [CaptureCanvasView] = []
    private let state = OverlayToolbarState()
    private var toolbar: NSHostingView<OverlayToolbarView>?
    private var editor: CaptureTextEditor?
    private var editTarget: (point: CGPoint, character: GlyphTarget?)?
    private let badge = DimensionBadgeView(frame: .zero)
    private let loupe = MagnifierLoupeView(frame: .zero)
    private var currentPoint = CGPoint.zero
    private var colorHex = ""
    private var hover = SnapHover()
    private var snapScroll = SnapScroll()
    private var settleTask: Task<Void, Never>?
    private var hoverRect: CGRect? { hover.rect }
    private var glyphs: [GlyphTarget] = []
    private var hoveredGlyph: GlyphTarget?
    private var selectedAnnotationID: UUID?
    private var hoveredAnnotationID: UUID?
    private var selectedAnnotation: AnnotationItem? {
        if case .moving(let drag) = gesture { return drag.preview }
        guard let id = selectedAnnotationID else { return nil }
        return content.document.items.first { $0.id == id }
    }
    private var glyphTask: Task<Void, Never>?
    private var outsidePreview: CGRect? {
        if case .outside(let press) = gesture { return press.preview }
        return nil
    }
    private var selection: CGRect? { outsidePreview ?? content.rect }
    private var gesture: Gesture?
    private enum Gesture {
        case creating(CGPoint, CGRect?)
        case outside(OutsideSelectionGesture)
        case adjusting(SelectionHandle, CGRect, CGPoint)
        case drawing
        case moving(AnnotationDrag)
    }
    private struct GlyphTarget: Sendable {
        let rect: CGRect
        let text: String
    }

    init(desktop: DesktopSnapshot, initialMode: CaptureLaunchMode, coordinator: AppCoordinator) {
        self.desktop = desktop
        self.initialMode = initialMode
        self.coordinator = coordinator
        content = SelectionContent(desktop: desktop)
        super.init()
    }

    func show() {
        currentPoint = desktop.point(fromScreen: NSEvent.mouseLocation)
        for tile in desktop.tiles {
            let window = CaptureWindow(contentRect: tile.snapshot.screenFrame, styleMask: [.borderless],
                                       backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = true
            window.hasShadow = false
            window.acceptsMouseMovedEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isReleasedWhenClosed = false
            let canvas = CaptureCanvasView(tile: tile, owner: self)
            window.contentView = canvas
            canvas.setBoundsOrigin(tile.frame.origin)
            windows.append(window)
            canvases.append(canvas)
            window.orderFrontRegardless()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(cancel),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let view = OverlayToolbarView(
            state: state,
            onTool: { [weak self] in self?.setTool($0) },
            onUndo: { [weak self] in self?.undo() },
            onRedo: { [weak self] in self?.redo() },
            onOCR: { [weak self] in self?.performVisionOCR() },
            onScroll: { [weak self] in self?.startLiveCapture(scroll: true) },
            onRecord: { [weak self] in self?.startLiveCapture(scroll: false) },
            onBeautify: { [weak self] in self?.export(.beautify) },
            onPin: { [weak self] in self?.export(.pin) },
            onSave: { [weak self] in self?.export(.save) },
            onCopy: { [weak self] in self?.export(.copy) },
            onCancel: { [weak self] in self?.cancel() }
        )
        toolbar = NSHostingView(rootView: view)
        NSApp.activate(ignoringOtherApps: true)
        if let canvas = canvas(at: currentPoint) ?? canvases.first {
            focus(canvas)
            moved(to: currentPoint, suppressSnap: NSEvent.modifierFlags.contains(.option))
        }
        // The first hit test above needs no pixels. Refine the display under
        // the pointer first and analyze the rest at background priority.
        for canvas in canvases { canvas.analyze(near: currentPoint) }
    }

    func close() {
        NotificationCenter.default.removeObserver(self)
        gesture = nil
        clearHover()
        NSCursor.arrow.set()
        dismissEditor()
        clearGlyphs()
        content.select(nil)
        toolbar?.removeFromSuperview()
        toolbar = nil
        for canvas in canvases { canvas.stop() }
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
        canvases.removeAll()
        windows.removeAll()
    }

    @objc private func cancel() { coordinator?.dismissOverlay() }

    private func focus(_ canvas: CaptureCanvasView) {
        canvas.window?.makeKeyAndOrderFront(nil)
        canvas.window?.makeFirstResponder(canvas)
    }

    private func canvas(at point: CGPoint) -> CaptureCanvasView? {
        canvases.first { $0.tile.frame.contains(point) }
    }

    private var selectionCanvas: CaptureCanvasView? {
        guard let selection else { return nil }
        if let here = canvas(at: currentPoint), here.bounds.intersects(selection) { return here }
        return canvases.first { $0.tile.frame.intersects(selection) }
    }

    private func redraw() {
        for canvas in canvases { canvas.needsDisplay = true }
    }

    private func mount(_ view: NSView, in canvas: CaptureCanvasView) {
        if view.superview !== canvas {
            view.removeFromSuperview()
            canvas.addSubview(view)
        }
    }

    private func showBadge(_ message: String? = nil) {
        guard let rect = selection, let canvas = selectionCanvas else { badge.removeFromSuperview(); return }
        mount(badge, in: canvas)
        let scale = desktop.scale(for: rect)
        let size = "\(Int((rect.width * scale).rounded())) × \(Int((rect.height * scale).rounded())) px"
        badge.update(text: message ?? size, for: rect.intersection(canvas.bounds), in: canvas.bounds)
    }

    private func positionToolbar() {
        guard outsidePreview == nil, let toolbar, let rect = selection, let canvas = selectionCanvas else { return }
        mount(toolbar, in: canvas)
        let visible = rect.intersection(canvas.bounds)
        let size = toolbar.fittingSize
        let available = canvas.bounds.insetBy(dx: 8, dy: 8)
        let x = max(available.minX, min(visible.midX - size.width / 2, available.maxX - size.width))
        let below = visible.maxY + 10
        let above = visible.minY - size.height - 10
        let y = below + size.height <= available.maxY ? below :
            (above >= available.minY ? above : available.maxY - size.height)
        toolbar.frame = CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size)
        if badge.superview === canvas && toolbar.frame.intersects(badge.frame) { badge.removeFromSuperview() }
    }

    private enum Output { case copy, save, pin, beautify }

    private func export(_ output: Output) {
        guard commitEditor(), let coordinator, selection != nil else { return }
        guard let image = content.image() else { showBadge("选区过大或无可用图像，请调整范围"); return }
        if output == .copy {
            guard coordinator.copyImageToClipboard(image, title: "截图") > 0 else {
                showBadge("复制失败，请重试或保存图片")
                return
            }
            coordinator.dismissOverlay()
            return
        }
        coordinator.dismissOverlay()
        switch output {
        case .save: coordinator.saveImageWithPanel(image)
        case .pin: coordinator.pin(image: image, title: "贴图")
        case .beautify: coordinator.openBeautifyStudio(with: image)
        case .copy: break
        }
    }

    private func performVisionOCR() {
        guard commitEditor(), let coordinator else { return }
        guard let job = content.takeRecognition() else { showBadge("无法读取选区，请调整范围"); return }
        coordinator.dismissOverlay()
        coordinator.runVisionOCR(job: job)
    }

    private func startLiveCapture(scroll: Bool) {
        guard commitEditor(), let rect = selection else { return }
        guard rect.width >= 40, rect.height >= 40 else {
            showBadge("范围太小，请拖动边角扩大选区")
            return
        }
        guard let target = desktop.singleDisplay(for: rect) else {
            showBadge("长截图和录屏请框选在同一块屏幕内")
            return
        }
        if scroll {
            coordinator?.startScrollCapture(snapshot: target.snapshot, selectionRect: target.local)
        } else {
            coordinator?.startRegionRecording(snapshot: target.snapshot, selectionRect: target.local)
        }
    }

    private func finalizeSelection() {
        if let rect = selection {
            // Match AppKit's point grid before cropping at each display's scale.
            // Edge detection may return fractional boundaries after downsampling.
            content.select(rect.integral.intersection(desktop.bounds))
        }
        let minimum = OutsideSelectionGesture.minimumSide
        guard let rect = selection, rect.width >= minimum, rect.height >= minimum, let canvas = selectionCanvas else {
            content.select(nil)
            badge.removeFromSuperview()
            redraw()
            return
        }
        focus(canvas)
        showBadge()
        redraw()
        switch initialMode {
        case .standard:
            updateAnnotationTools()
            positionToolbar()
            // Speculate only after mouse-up. Never write out an automatic result.
            content.recognize()
            if state.activeTool == .annotate(.replaceCharacter) { locateGlyphs() }
        case .ocr: performVisionOCR()
        case .scrollCapture: startLiveCapture(scroll: true)
        case .recordRegion: startLiveCapture(scroll: false)
        case .fullScreen: export(.copy)
        }
    }

    private func setTool(_ tool: OverlayTool?) {
        guard commitEditor() else { return }
        guard tool != .move || state.hasEditableAnnotations else { return }
        state.activeTool = tool == state.activeTool ? nil : tool
        selectedAnnotationID = state.activeTool == .move ? content.lastEditableAnnotation?.id : nil
        hoveredAnnotationID = nil
        clearGlyphs()
        if state.activeTool == .annotate(.replaceCharacter) { locateGlyphs() }
        moved(to: desktop.point(fromScreen: NSEvent.mouseLocation), suppressSnap: false)
        showBadge()
        positionToolbar()
        Task { @MainActor [weak self] in self?.positionToolbar() }
        redraw()
    }

    private func undo() {
        guard commitEditor() else { return }
        content.undo()
        changed()
    }

    private func redo() {
        guard commitEditor() else { return }
        content.redo()
        changed()
    }

    private func changed() {
        state.canUndo = content.document.canUndo
        state.canRedo = content.document.canRedo
        if gesture == nil { updateAnnotationTools() }
        clearGlyphs()
        if state.activeTool == .annotate(.replaceCharacter) { locateGlyphs() }
        if state.activeTool == .move { moved(to: currentPoint, suppressSnap: false) }
        if state.activeTool == nil { positionToolbar() }
        redraw()
    }

    private func updateAnnotationTools() {
        let latest = content.lastEditableAnnotation
        if state.activeTool == .move {
            if latest == nil { state.activeTool = nil }
            // Removing a selection must not arm another annotation for deletion.
            if selectedAnnotation == nil { selectedAnnotationID = nil }
            hoveredAnnotationID = nil
        }
        let showHand = latest != nil
        if state.hasEditableAnnotations != showHand {
            state.hasEditableAnnotations = showHand
            // The first/last annotation changes the intrinsic toolbar width.
            positionToolbar()
            Task { @MainActor [weak self] in self?.positionToolbar() }
        }
    }

    // MARK: Text and single-character editing

    private func clearGlyphs() {
        glyphTask?.cancel()
        glyphTask = nil
        glyphs = []
        hoveredGlyph = nil
        state.characterHint = ""
    }

    private func locateGlyphs() {
        guard let rect = selection, let job = content.recognize() else { return }
        state.characterHint = "正在定位文字…"
        glyphTask = Task { [weak self] in
            do {
                let result = try await job.result()
                let image = job.image
                let sx = rect.width / CGFloat(image.width), sy = rect.height / CGFloat(image.height)
                let worker = Task.detached(priority: .userInitiated) {
                    var targets: [GlyphTarget] = []
                    for line in result.lines {
                        if Task.isCancelled { break }
                        for char in CharacterEditing.characters(in: image, text: line.text, lineBounds: line.bounds) {
                            let box = char.bounds.applying(CGAffineTransform(scaleX: sx, y: sy))
                                .offsetBy(dx: rect.minX, dy: rect.minY)
                            if !box.isEmpty { targets.append(GlyphTarget(rect: box, text: char.text)) }
                        }
                    }
                    return targets
                }
                let targets = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, let self else { return }
                self.glyphs = targets
                self.state.characterHint = targets.isEmpty ? "未找到可修改的文字，请调整选区" : "点击要改的字，输入后按回车 · 留空可擦除"
                self.hoveredGlyph = self.glyph(at: self.currentPoint)
                self.redraw()
            } catch {
                if !Task.isCancelled { self?.state.characterHint = "文字定位失败，请重新框选" }
            }
        }
    }

    private func glyph(at point: CGPoint) -> GlyphTarget? {
        glyphs.filter { $0.rect.insetBy(dx: -2, dy: -2).contains(point) }
            .min { hypot($0.rect.midX - point.x, $0.rect.midY - point.y) < hypot($1.rect.midX - point.x, $1.rect.midY - point.y) }
    }

    private func edit(at point: CGPoint, glyph: GlyphTarget? = nil) {
        guard let canvas = canvas(at: point) else { return }
        focus(canvas)
        let box = canvas.bounds.insetBy(dx: 6, dy: 6)
        let size = glyph == nil ? CGSize(width: 270, height: 82) : CGSize(width: 88, height: 40)
        let origin = CGPoint(x: max(box.minX, min(point.x, box.maxX - size.width)),
                             y: max(box.minY, min(point.y, box.maxY - size.height)))
        let field = CaptureTextEditor(frame: CGRect(origin: origin, size: size))
        field.isRichText = false
        field.allowsUndo = true
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isVerticallyResizable = false
        field.isHorizontallyResizable = false
        field.textContainer?.widthTracksTextView = true
        field.textContainerInset = NSSize(width: 5, height: 6)
        field.font = .systemFont(ofSize: glyph == nil ? 15 : 20)
        field.backgroundColor = .textBackgroundColor
        field.textColor = .textColor
        field.insertionPointColor = .textColor
        field.wantsLayer = true
        field.layer?.cornerRadius = 6
        field.layer?.borderWidth = 1.5
        field.layer?.borderColor = NSColor.systemBlue.cgColor
        field.singleCharacter = glyph != nil
        field.string = glyph?.text ?? ""
        field.commit = { [weak self] in self?.commitEditor() }
        editor = field
        editTarget = (point, glyph)
        canvas.addSubview(field)
        canvas.window?.makeFirstResponder(field)
        field.selectAll(nil)
        showBadge(glyph == nil ? "回车添加 · ⇧回车换行 · Esc 退出截屏" : "输入一个字 · 回车确认 · Esc 退出截屏")
    }

    private func dismissEditor() {
        guard let field = editor else { return }
        let parent = field.superview
        field.removeFromSuperview()
        parent?.window?.makeFirstResponder(parent)
        editor = nil
        editTarget = nil
        showBadge()
    }

    @discardableResult
    private func commitEditor() -> Bool {
        guard let field = editor, let target = editTarget else { return true }
        let value = field.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let glyph = target.character {
            guard value.count <= 1 else {
                showBadge("一次只能替换一个字")
                field.selectAll(nil)
                return false
            }
            dismissEditor()
            guard value != glyph.text else { return true }
            let box = glyph.rect
            content.add(AnnotationItem(tool: .replaceCharacter, color: state.color, lineWidth: 1,
                points: [CodablePoint(box.origin), CodablePoint(CGPoint(x: box.maxX, y: box.maxY))],
                text: value, originalText: glyph.text))
        } else {
            dismissEditor()
            guard !value.isEmpty else { return true }
            content.add(AnnotationItem(tool: .text, color: state.color, lineWidth: state.lineWidth,
                                       points: [CodablePoint(target.point)], text: value))
        }
        changed()
        return true
    }

    // MARK: Hit testing and gestures

    fileprivate func keyDown(_ event: NSEvent) {
        if event.keyCode == 53 {
            cancel()
            return
        }
        guard gesture == nil else { return }
        if event.keyCode == 51 || event.keyCode == 117 { // Backspace / forward Delete
            guard !event.isARepeat, editor == nil, state.activeTool == .move,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  let item = selectedAnnotation else { return }
            content.removeAnnotation(id: item.id)
            changed()
            return
        }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.keyCode == 48, selection == nil {
            stepHover(outward: !event.modifierFlags.contains(.shift), wrap: true)
            return
        }
        if selection == nil {
            if key == "c", !colorHex.isEmpty {
                coordinator?.copyTextToClipboard(colorHex)
                coordinator?.showToast("已复制色值 \(colorHex)")
            }
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { export(.copy); return }
        if event.modifierFlags.contains(.command) {
            switch key {
            case "c": export(.copy)
            case "z": event.modifierFlags.contains(.shift) ? redo() : undo()
            case "s": export(.save)
            case "o": performVisionOCR()
            case "p": export(.pin)
            default: break
            }
        } else if initialMode == .standard {
            switch key {
            case "h" where !event.isARepeat: setTool(.move)
            case "r": setTool(.annotate(.rect))
            case "a": setTool(.annotate(.arrow))
            case "p": setTool(.annotate(.pen))
            case "t": setTool(.annotate(.text))
            case "e": setTool(.annotate(.replaceCharacter))
            case "m": setTool(.annotate(.mosaic))
            case " ": setTool(nil)
            default: break
            }
        }
    }

    fileprivate func analysisReady(_ canvas: CaptureCanvasView) {
        // An empty hover while the pointer is on this display means Option is
        // held. A late result must never override it or a mouse-down target.
        if selection == nil, gesture == nil, hoverRect != nil, canvas.bounds.contains(currentPoint) {
            updateHover(at: currentPoint, on: canvas)
        }
    }

    private func clearHover() {
        settleTask?.cancel()
        settleTask = nil
        hover = SnapHover()
        snapScroll = SnapScroll()
    }

    private func updateHover(at point: CGPoint, on canvas: CaptureCanvasView) {
        let origin = canvas.bounds.origin
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        let targets = canvas.smart.targets(at: local)
        let boxes = targets.choices.map { $0.offsetBy(dx: origin.x, dy: origin.y) }
        let preferred = targets.preferred?.offsetBy(dx: origin.x, dy: origin.y)
        let front = canvas.smart.frontWindow(at: local)?.offsetBy(dx: origin.x, dy: origin.y)
        let previous = hoverRect
        hover.update(at: point, choices: boxes, window: front, now: ProcessInfo.processInfo.systemUptime,
                     preferred: preferred)
        if previous != hoverRect { redraw() }
        scheduleRefinement()
    }

    private func scheduleRefinement() {
        // At most one wake-up is pending, even for a high polling-rate mouse.
        guard let deadline = hover.deadline, settleTask == nil else { return }
        let delay = max(0, deadline - ProcessInfo.processInfo.systemUptime)
        settleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.settleTask = nil
            guard self.gesture == nil, self.selection == nil else { return }
            let previous = self.hoverRect
            self.hover.settle(at: ProcessInfo.processInfo.systemUptime)
            if self.hoverRect != previous { self.redraw() }
            self.scheduleRefinement()
        }
    }

    private func stepHover(outward: Bool, wrap: Bool) {
        let previous = hoverRect
        hover.step(outward: outward, wrap: wrap)
        if previous != hoverRect { redraw() }
    }

    fileprivate func scrolled(at point: CGPoint, event: NSEvent) {
        guard gesture == nil, selection == nil, !event.modifierFlags.contains(.option),
              event.momentumPhase.isEmpty, let canvas = canvas(at: point) else { return }
        if event.phase.contains(.began) { snapScroll = SnapScroll() }
        guard let outward = snapScroll.step(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                                           precise: event.hasPreciseScrollingDeltas, now: event.timestamp) else { return }
        currentPoint = point
        updateHover(at: point, on: canvas)
        stepHover(outward: outward, wrap: false)
    }

    fileprivate func moved(to pt: CGPoint, suppressSnap: Bool) {
        guard gesture == nil, let canvas = canvas(at: pt) else { return }
        currentPoint = pt
        if let rect = selection {
            if state.activeTool == .move {
                let hover: UUID?
                if let item = selectedAnnotation, let controls = AnnotationControls(item, in: rect),
                   let handle = controls.hitTest(pt) {
                    controls.cursor(for: handle).set()
                    hover = nil
                } else {
                    let item = content.annotation(at: pt)
                    (item == nil ? NSCursor.arrow : NSCursor.openHand).set()
                    hover = item?.id == selectedAnnotationID ? nil : item?.id
                }
                if hoveredAnnotationID != hover {
                    hoveredAnnotationID = hover
                    redraw()
                }
                return
            }
            let next = glyph(at: pt)
            if hoveredGlyph?.rect != next?.rect {
                hoveredGlyph = next
                redraw()
            }
            let hit = SelectionHandle.hitTest(pt, in: rect, tolerance: 5)
            switch hit {
            case .left, .right: NSCursor.resizeLeftRight.set()
            case .top, .bottom: NSCursor.resizeUpDown.set()
            case .move where state.activeTool == nil: NSCursor.openHand.set()
            case .move where state.activeTool == .annotate(.text) || state.activeTool == .annotate(.replaceCharacter): NSCursor.iBeam.set()
            default: NSCursor.crosshair.set()
            }
            return
        }
        NSCursor.crosshair.set()
        let local = CGPoint(x: pt.x - canvas.bounds.minX, y: pt.y - canvas.bounds.minY)
        let previous = hoverRect
        if suppressSnap {
            clearHover()
            if previous != nil { redraw() }
        } else {
            updateHover(at: pt, on: canvas)
        }
        let colors = canvas.sample(at: local)
        colorHex = colors.hex
        mount(loupe, in: canvas)
        loupe.update(point: pt, snapshot: canvas.tile.snapshot, hex: colors.hex, rgb: colors.rgb, in: canvas.bounds)
    }

    fileprivate func pressed(at point: CGPoint, event: NSEvent) {
        // Committing the previous replacement invalidates the OCR result. Keep
        // the user's next click even when that happens in the same mouseDown.
        let target = glyph(at: point)
        guard commitEditor() else { return }
        currentPoint = point
        if let canvas = canvas(at: point) { focus(canvas) }
        // An annotation handle can be outside the crop. It takes precedence
        // over a press in the dimmed area, even in a very small selection.
        if state.activeTool == .move, let selection, let item = selectedAnnotation,
           let controls = AnnotationControls(item, in: selection), let handle = controls.hitTest(point) {
            hoveredAnnotationID = nil
            gesture = .moving(AnnotationDrag(item, at: point, in: selection, handle: handle))
            controls.cursor(for: handle).set()
            redraw()
            return
        }
        if let selection, let press = OutsideSelectionGesture(at: point, selection: selection,
                                                              within: desktop.bounds, allowsResize: state.activeTool != .move) {
            gesture = .outside(press)
            return
        }
        if state.activeTool == .move, let selection {
            hoveredAnnotationID = nil
            if let item = content.annotation(at: point) {
                selectedAnnotationID = item.id
                gesture = .moving(AnnotationDrag(item, at: point, in: selection))
                NSCursor.closedHand.set()
            } else {
                selectedAnnotationID = nil
                NSCursor.arrow.set()
            }
            redraw()
            return
        }
        if let sel = selection, let handle = SelectionHandle.hitTest(point, in: sel, tolerance: 5) {
            if state.activeTool == .annotate(.replaceCharacter), let target, sel.contains(point) {
                let handleX = [sel.minX, sel.midX, sel.maxX].contains { abs($0 - point.x) <= 4 }
                let handleY = [sel.minY, sel.midY, sel.maxY].contains { abs($0 - point.y) <= 4 }
                if handle == .move || !handleX || !handleY {
                    edit(at: point, glyph: target)
                    return
                }
            }
            if handle != .move || state.activeTool == nil {
                if event.clickCount == 2 && handle == .move { export(.copy); return }
                gesture = .adjusting(handle, sel, point)
                if handle == .move { NSCursor.closedHand.set() }
                toolbar?.removeFromSuperview()
                return
            }
            guard case .annotate(let tool) = state.activeTool else { return }
            switch tool {
            case .replaceCharacter:
                showBadge(glyphTask != nil && glyphs.isEmpty ? state.characterHint : "请点击高亮的文字")
            case .text:
                edit(at: point)
            case .step:
                content.add(AnnotationItem(tool: tool, color: state.color, lineWidth: state.lineWidth, points: [CodablePoint(point)]))
                changed()
            default:
                content.add(AnnotationItem(tool: tool, color: state.color, lineWidth: state.lineWidth,
                                           points: [CodablePoint(point), CodablePoint(point)]))
                gesture = .drawing
                changed()
            }
            return
        }
        let candidate: CGRect?
        if !event.modifierFlags.contains(.option), let canvas = canvas(at: point) {
            // Refresh the window under a coalesced mouse event. Commit the
            // highlighted level, never a finer result delivered after this press.
            updateHover(at: point, on: canvas)
            candidate = hoverRect
        } else {
            candidate = nil
        }
        gesture = .creating(point, candidate)
        startNewSelection(nil)
        loupe.removeFromSuperview()
        badge.removeFromSuperview()
        redraw()
    }

    private func startNewSelection(_ rect: CGRect?) {
        state.activeTool = nil
        clearGlyphs()
        content.select(rect, newSelection: true)
        state.canUndo = false
        state.canRedo = false
        state.hasEditableAnnotations = false
        selectedAnnotationID = nil
        hoveredAnnotationID = nil
        clearHover()
        toolbar?.removeFromSuperview()
    }

    fileprivate func dragged(to point: CGPoint, snapAngle: Bool = false) {
        guard let gesture else { return }
        let pt = CGPoint(x: min(max(0, point.x.rounded()), desktop.bounds.maxX),
                         y: min(max(0, point.y.rounded()), desktop.bounds.maxY))
        currentPoint = pt
        switch gesture {
        case .creating(let origin, _):
            let area = CGRect(x: origin.x, y: origin.y, width: pt.x - origin.x, height: pt.y - origin.y)
            content.select(area.standardized.intersection(desktop.bounds))
        case .outside(var press):
            press.update(to: point)
            guard press.preview != nil else { return }
            self.gesture = .outside(press)
            toolbar?.removeFromSuperview()
        case .adjusting(let handle, let initial, let origin):
            let delta = CGSize(width: (point.x - origin.x).rounded(), height: (point.y - origin.y).rounded())
            clearGlyphs()
            content.select(handle.adjusting(initial, delta: delta, within: desktop.bounds,
                                            minimum: OutsideSelectionGesture.minimumSide))
        case .moving(var drag):
            drag.update(to: point, snap: snapAngle)
            self.gesture = .moving(drag)
            switch drag.handle {
            case .rotate: showBadge(String(format: "%.0f°", drag.preview.rotation * 180 / .pi))
            case .scale: showBadge(String(format: "%.0f%%", drag.preview.scale * 100))
            case .move: break
            }
            redraw()
            return
        case .drawing:
            guard let sel = selection, var item = content.document.items.last else { return }
            let next = CGPoint(x: max(sel.minX, min(pt.x, sel.maxX)), y: max(sel.minY, min(pt.y, sel.maxY)))
            if item.tool == .pen { item.points.append(CodablePoint(next)) }
            else { item.points[1] = CodablePoint(next) }
            content.updateLast(item)
            redraw()
            return
        }
        showBadge()
        redraw()
    }

    fileprivate func released(at point: CGPoint, snapAngle: Bool = false) {
        guard let gesture else { return }
        if case .outside(var press) = gesture {
            let result = press.finish(at: point)
            self.gesture = nil
            currentPoint = point
            if result.newSelection {
                startNewSelection(result.rect)
            } else if result.rect != content.rect {
                clearGlyphs()
                content.select(result.rect)
            } else {
                // An undersized replacement only hid the editing UI. Keep the
                // existing image and OCR work, including any pending glyph lookup.
                showBadge()
                positionToolbar()
                redraw()
                return
            }
            finalizeSelection()
            return
        }
        if case .moving(var drag) = gesture {
            drag.update(to: point, snap: snapAngle)
            self.gesture = nil
            currentPoint = point
            content.commit(drag)
            changed()
            showBadge()
            return
        }
        if case .creating(let start, let candidate) = gesture,
           hypot(start.x - point.x, start.y - point.y) < OutsideSelectionGesture.dragThreshold {
            content.select(candidate)
        } else {
            dragged(to: point)
        }
        self.gesture = nil
        if case .drawing = gesture {
            updateAnnotationTools()
            return
        }
        if selection == nil || (selection?.isEmpty == true) {
            content.select(nil)
            moved(to: point, suppressSnap: false)
        } else {
            finalizeSelection()
        }
    }

    // MARK: Rendering

    fileprivate func draw(_ canvas: CaptureCanvasView, in ctx: CGContext) {
        let bounds = canvas.bounds
        func drawImage(_ image: CGImage, in rect: CGRect) {
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
            ctx.restoreGState()
        }
        drawImage(canvas.tile.snapshot.image, in: bounds)
        let area = selection ?? hoverRect
        ctx.setFillColor(CGColor(gray: 0, alpha: selection == nil ? 0.34 : 0.48))
        ctx.addRect(bounds)
        if let area, area.intersects(bounds) { ctx.addRect(area.intersection(bounds)) }
        ctx.drawPath(using: .eoFill)
        guard let rect = area, !rect.isEmpty, rect.intersects(bounds.insetBy(dx: -6, dy: -6)) else { return }

        switch gesture {
        case .adjusting: break
        case .outside where outsidePreview != nil: break
        case .moving(let drag): content.drawPreview(drag, in: ctx)
        default:
            if selection != nil, !content.document.items.isEmpty, let annotated = content.image() {
                drawImage(annotated, in: rect)
            }
        }
        let blue = CGColor(red: 0.04, green: 0.52, blue: 1, alpha: 1)
        ctx.setStrokeColor(blue)
        ctx.setLineWidth(1.5)
        ctx.stroke(rect.insetBy(dx: 0.75, dy: 0.75))
        guard selection != nil, outsidePreview == nil else { return }

        if state.activeTool == .move {
            if let id = hoveredAnnotationID, let item = content.document.items.first(where: { $0.id == id }) {
                AnnotationControls(item, in: rect)?.draw(in: ctx, selected: false)
            }
            if let item = selectedAnnotation {
                var side: AnnotationControls.RotationSide?
                if case .moving(let drag) = gesture { side = drag.rotationSide }
                AnnotationControls(item, in: rect, rotationSide: side)?.draw(in: ctx, selected: true)
            }
            return
        }
        if state.activeTool == .annotate(.replaceCharacter) {
            if let hoveredGlyph {
                ctx.setFillColor(CGColor(red: 0.04, green: 0.52, blue: 1, alpha: 0.22))
                ctx.fill(hoveredGlyph.rect)
                ctx.stroke(hoveredGlyph.rect)
            }
        }
        for x in [rect.minX, rect.midX, rect.maxX] {
            for y in [rect.minY, rect.midY, rect.maxY] where x != rect.midX || y != rect.midY {
                let handle = CGRect(x: x - 4, y: y - 4, width: 8, height: 8)
                ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                ctx.addPath(CGPath(roundedRect: handle, cornerWidth: 2, cornerHeight: 2, transform: nil))
                ctx.drawPath(using: .fillStroke)
            }
        }
    }
}

private final class CaptureWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    // Route Escape before AppKit dispatches to a toolbar control or an editor
    // with marked text. Only the capture windows opt into this behavior.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, let canvas = contentView as? CaptureCanvasView {
            canvas.keyDown(with: event)
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let responder = firstResponder as? CaptureCanvasView, event.modifierFlags.contains(.command),
           let key = event.charactersIgnoringModifiers?.lowercased(), ["c", "s", "o", "p", "z"].contains(key) {
            responder.keyDown(with: event)
            return true
        }
        if let editor = firstResponder as? CaptureTextEditor,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": editor.selectAll(nil)
            case "c": editor.copy(nil)
            case "v": editor.pasteAsPlainText(nil)
            case "x": editor.cut(nil)
            case "z": editor.undoManager?.undo()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class CaptureCanvasView: NSView {
    let tile: DesktopSnapshot.Tile
    weak var owner: CaptureOverlayWindowController?
    private var analysisTask: Task<Void, Never>?
    private(set) var smart: SmartSelection
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(tile: DesktopSnapshot.Tile, owner: CaptureOverlayWindowController) {
        self.tile = tile
        self.owner = owner
        self.smart = SmartSelection(canvasSize: tile.frame.size, windows: tile.snapshot.windowRects)
        super.init(frame: CGRect(origin: .zero, size: tile.frame.size))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    func analyze(near point: CGPoint) {
        let active = tile.frame.contains(point)
        analysisTask = Task.detached(priority: active ? .userInitiated : .utility) { [weak self, tile, smart] in
            var index = smart
            if active {
                let local = CGPoint(x: point.x - tile.frame.minX, y: point.y - tile.frame.minY)
                index = index.analyzing(tile.snapshot.image, near: local)
                guard !Task.isCancelled else { return }
                await self?.publish(index)
            }
            guard !Task.isCancelled else { return }
            let complete = index.analyzing(tile.snapshot.image)
            await self?.publish(complete)
        }
    }

    private func publish(_ index: SmartSelection) {
        guard !Task.isCancelled, let owner else { return }
        smart = index
        owner.analysisReady(self)
    }

    func stop() {
        analysisTask?.cancel()
        owner = nil
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func keyDown(with event: NSEvent) { owner?.keyDown(event) }
    override func mouseMoved(with event: NSEvent) {
        owner?.moved(to: point(event), suppressSnap: event.modifierFlags.contains(.option))
    }
    override func scrollWheel(with event: NSEvent) {
        owner?.scrolled(at: point(event), event: event)
    }
    override func flagsChanged(with event: NSEvent) {
        owner?.moved(to: convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil),
                     suppressSnap: event.modifierFlags.contains(.option))
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { owner?.pressed(at: point(event), event: event) }
    override func mouseDragged(with event: NSEvent) {
        owner?.dragged(to: point(event), snapAngle: event.modifierFlags.contains(.shift))
    }
    override func mouseUp(with event: NSEvent) {
        owner?.released(at: point(event), snapAngle: event.modifierFlags.contains(.shift))
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        owner?.draw(self, in: ctx)
    }

    func sample(at local: CGPoint) -> (hex: String, rgb: String) {
        let scale = tile.snapshot.backingScaleFactor
        let sample = CGRect(x: floor(local.x * scale), y: floor(local.y * scale), width: 1, height: 1)
        guard let pixel = tile.snapshot.image.cropping(to: sample),
              let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let buffer = ctx.data else { return ("", "") }
        ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return withExtendedLifetime(ctx) {
            let bytes = buffer.assumingMemoryBound(to: UInt8.self)
            return (String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2]), "\(bytes[0]), \(bytes[1]), \(bytes[2])")
        }
    }
}
