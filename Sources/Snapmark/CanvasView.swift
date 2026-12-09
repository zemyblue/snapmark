import AppKit
import Carbon.HIToolbox

/// 캔버스를 넓히는 방향.
enum CanvasEdge: Int, CaseIterable {
    case top, bottom, left, right
}

/// 자르기 영역 손잡이. x·y 는 움직이는 변(-1 왼쪽/위, 1 오른쪽/아래, 0 없음).
enum CropHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    var x: Int {
        switch self {
        case .topLeft, .left, .bottomLeft: return -1
        case .topRight, .right, .bottomRight: return 1
        case .top, .bottom: return 0
        }
    }

    var y: Int {
        switch self {
        case .topLeft, .top, .topRight: return -1
        case .bottomLeft, .bottom, .bottomRight: return 1
        case .left, .right: return 0
        }
    }

    var isCorner: Bool { x != 0 && y != 0 }

    /// 손잡이가 놓이는 점.
    func point(in r: CGRect) -> CGPoint {
        CGPoint(x: x < 0 ? r.minX : (x > 0 ? r.maxX : r.midX), y: y < 0 ? r.minY : (y > 0 ? r.maxY : r.midY))
    }

    /// 손잡이를 끌어 바꾼 영역(이미지 픽셀). bounds 안으로 자르고, 최소 1픽셀.
    func resized(_ r: CGRect, to p: CGPoint, within bounds: CGRect) -> CGRect {
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        let q = CGPoint(x: min(max(p.x, bounds.minX), bounds.maxX), y: min(max(p.y, bounds.minY), bounds.maxY))
        if x < 0 { minX = min(q.x, maxX - 1) } else if x > 0 { maxX = max(q.x, minX + 1) }
        if y < 0 { minY = min(q.y, maxY - 1) } else if y > 0 { maxY = max(q.y, minY + 1) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// 이미지를 보여 주고 주석을 그리는 화면. NSScrollView 의 문서 뷰로 들어간다. 모델은 이미지 픽셀 좌표로 둔다.
final class CanvasView: NSView, NSTextFieldDelegate {
    private(set) var state: DocumentState
    let pixelScale: CGFloat
    private var pixelatedCache: CGImage?
    private var pixelatedDirty = true

    var tool: ToolKind = .arrow { didSet { toolChanged(from: oldValue) } }
    var color: NSColor = Palette.colors[Palette.defaultColorIndex] { didSet { onColorChange?() } }
    var onColorChange: (() -> Void)?
    var sizeIndex = Palette.defaultSizeIndex
    var stampKind: StampKind = StampKind.defaultKind

    /// nil 이면 창에 맞춤. 아니면 1픽셀당 포인트.
    var zoom: CGFloat? { didSet { relayout(keepCenter: true); onZoomChange?() } }

    private(set) var selectedID: UUID? { didSet { if oldValue != selectedID { needsDisplay = true; onSelectionChange?() } } }
    private var inProgress: Annotation?
    private var dragOrigin: CGPoint?
    private var moveStartState: DocumentState?
    private var movingSelection = false
    private var lastDragPoint: CGPoint?
    private(set) var cropRect: CGRect? { didSet { onCropChange?() } }
    /// 자르기 모드 안에서 자르기/크기 조정.
    var cropMode: CropMode = .crop { didSet { if oldValue != cropMode { resizePreview = 1; relayout(); onCropChange?() } } }
    /// 크기 조정 미리보기 배율(적용 전).
    var resizePreview: CGFloat = 1 { didSet { if oldValue != resizePreview { relayout(); onCropChange?() } } }
    private var cropDragHandle: CropHandle?
    private var cropDragStartRect: CGRect?

    private var undoStack: [DocumentState] = []
    private var redoStack: [DocumentState] = []

    private var textField: NSTextField?
    private var editingTextID: UUID?
    private var editingTextOrigin: CGPoint = .zero
    private var editingFontSize: CGFloat = 0

    private(set) var expandButtons: [CanvasEdge: DrawnButton] = [:]
    private var hoverEdge: CanvasEdge?

    var onChange: (() -> Void)?
    var onCropChange: (() -> Void)?
    /// 자르기 모드에서 Enter(true)·Esc(false).
    var onCropCommand: ((Bool) -> Void)?
    var onToolChange: (() -> Void)?
    var onSelectionChange: (() -> Void)?
    var onToolShortcut: ((ToolKind) -> Void)?
    var onOpenImage: ((URL) -> Void)?
    var onZoomChange: (() -> Void)?
    var onEscape: (() -> Void)?

    init(image: CGImage, pixelScale: CGFloat) {
        state = DocumentState(base: image, annotations: [])
        self.pixelScale = pixelScale
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
        for edge in CanvasEdge.allCases {
            let b = DrawnButton(help: AXHelp.expand, target: self, action: #selector(expandPressed(_:)))
            b.tag = edge.rawValue
            b.drawer = { [weak self] btn, r in self?.drawExpandButton(edge, btn, in: r) }
            b.alphaValue = 0
            expandButtons[edge] = b
            addSubview(b)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var imagePixelSize: CGSize { CGSize(width: state.base.width, height: state.base.height) }
    var strokeWidth: CGFloat { Palette.strokeWidths[sizeIndex] * pixelScale }
    var fontSize: CGFloat { Palette.fontSizes[sizeIndex] * pixelScale }
    var selectedAnnotation: Annotation? { state.annotations.first { $0.id == selectedID } }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var hasAnnotations: Bool { !state.annotations.isEmpty }

    // MARK: 확대와 배치

    private var margin: CGFloat { tool == .crop ? CanvasLayout.cropFitMargin : CanvasLayout.fitMargin }

    var isResizePreviewing: Bool { tool == .crop && cropMode == .resize }

    /// 크기 조정 미리보기까지 반영한 이미지 크기(픽셀).
    var previewPixelSize: CGSize {
        let k = isResizePreviewing ? resizePreview : 1
        return CGSize(width: (imagePixelSize.width * k).rounded(), height: (imagePixelSize.height * k).rounded())
    }

    var fullImageRect: CGRect { CGRect(origin: .zero, size: imagePixelSize) }

    /// 스크롤 뷰에서 보이는 크기.
    var viewportSize: CGSize { enclosingScrollView?.contentSize ?? bounds.size }

    /// 창에 맞춘 배율(1픽셀이 몇 포인트인지).
    var fitScale: CGFloat {
        let v = viewportSize
        let s = min((v.width - margin * 2) / imagePixelSize.width, (v.height - margin * 2) / imagePixelSize.height)
        return max(min(s, ZoomLevel.maxFitScale), ZoomLevel.minScale)
    }

    var displayScale: CGFloat { (zoom ?? fitScale) * (isResizePreviewing ? resizePreview : 1) }

    /// 아래 막대에 보일 배율 글("88%").
    var zoomLabel: String { "\(Int((displayScale * 100 + 0.001).rounded(.down)))%" }

    var imageOrigin: CGPoint {
        let s = displayScale
        return CGPoint(x: ((bounds.width - imagePixelSize.width * s) / 2).rounded(),
                       y: ((bounds.height - imagePixelSize.height * s) / 2).rounded())
    }

    var imageViewRect: CGRect {
        let o = imageOrigin, s = displayScale
        return CGRect(x: o.x, y: o.y, width: imagePixelSize.width * s, height: imagePixelSize.height * s)
    }

    /// 배율·이미지 크기·보이는 크기가 바뀌면 뷰 크기를 다시 정한다.
    func relayout(keepCenter: Bool = false) {
        let v = viewportSize
        let s = displayScale
        let need = CGSize(width: (imagePixelSize.width * s + margin * 2).rounded(.up),
                          height: (imagePixelSize.height * s + margin * 2).rounded(.up))
        let size = CGSize(width: max(v.width, need.width), height: max(v.height, need.height))
        var centerFraction = CGPoint(x: 0.5, y: 0.5)
        if keepCenter, let clip = enclosingScrollView?.contentView, bounds.width > 0, bounds.height > 0 {
            let vis = clip.documentVisibleRect
            centerFraction = CGPoint(x: vis.midX / bounds.width, y: vis.midY / bounds.height)
        }
        if frame.size != size { setFrameSize(size) }
        if keepCenter, let clip = enclosingScrollView?.contentView {
            let target = CGPoint(x: size.width * centerFraction.x - v.width / 2, y: size.height * centerFraction.y - v.height / 2)
            clip.scroll(to: CGPoint(x: max(0, min(target.x, size.width - v.width)), y: max(0, min(target.y, size.height - v.height))))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        layoutExpandButtons()
        textField.map { positionTextField($0) }
        needsDisplay = true
    }

    func zoomIn() { zoom = min(displayScale * ZoomLevel.stepFactor, ZoomLevel.maxScale) }
    func zoomOut() { zoom = max(displayScale / ZoomLevel.stepFactor, ZoomLevel.minScale) }

    func toImage(_ viewPoint: CGPoint) -> CGPoint {
        let o = imageOrigin, s = displayScale
        return CGPoint(x: (viewPoint.x - o.x) / s, y: (viewPoint.y - o.y) / s)
    }

    func toView(_ imagePoint: CGPoint) -> CGPoint {
        let o = imageOrigin, s = displayScale
        return CGPoint(x: imagePoint.x * s + o.x, y: imagePoint.y * s + o.y)
    }

    private func point(for event: NSEvent) -> CGPoint { toImage(convert(event.locationInWindow, from: nil)) }

    // MARK: 캔버스 확장 버튼

    private func layoutExpandButtons() {
        let r = imageViewRect, gap = CanvasLayout.expandButtonGap
        let long = CanvasLayout.expandButtonLong, short = CanvasLayout.expandButtonShort
        for (edge, b) in expandButtons {
            switch edge {
            case .top: b.frame = CGRect(x: (r.midX - long / 2).rounded(), y: r.minY - gap - short, width: long, height: short)
            case .bottom: b.frame = CGRect(x: (r.midX - long / 2).rounded(), y: r.maxY + gap, width: long, height: short)
            case .left: b.frame = CGRect(x: r.minX - gap - short, y: (r.midY - long / 2).rounded(), width: short, height: long)
            case .right: b.frame = CGRect(x: r.maxX + gap, y: (r.midY - long / 2).rounded(), width: short, height: long)
            }
        }
    }

    private func drawExpandButton(_ edge: CanvasEdge, _ b: DrawnButton, in r: CGRect) {
        let bg = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
        NSColor(white: b.isHighlighted ? 0.45 : 0.32, alpha: 0.9).setFill()
        bg.fill()
        let c = CGPoint(x: r.midX, y: r.midY), a: CGFloat = 5
        let p = NSBezierPath()
        switch edge {
        case .top: p.move(to: CGPoint(x: c.x - a, y: c.y + a / 2)); p.line(to: CGPoint(x: c.x, y: c.y - a / 2)); p.line(to: CGPoint(x: c.x + a, y: c.y + a / 2))
        case .bottom: p.move(to: CGPoint(x: c.x - a, y: c.y - a / 2)); p.line(to: CGPoint(x: c.x, y: c.y + a / 2)); p.line(to: CGPoint(x: c.x + a, y: c.y - a / 2))
        case .left: p.move(to: CGPoint(x: c.x + a / 2, y: c.y - a)); p.line(to: CGPoint(x: c.x - a / 2, y: c.y)); p.line(to: CGPoint(x: c.x + a / 2, y: c.y + a))
        case .right: p.move(to: CGPoint(x: c.x - a / 2, y: c.y - a)); p.line(to: CGPoint(x: c.x + a / 2, y: c.y)); p.line(to: CGPoint(x: c.x - a / 2, y: c.y + a))
        }
        p.lineWidth = 2
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        NSColor.white.setStroke()
        p.stroke()
    }

    @objc private func expandPressed(_ sender: NSButton) {
        guard let edge = CanvasEdge(rawValue: sender.tag) else { return }
        expandCanvas(edge: edge, points: CanvasLayout.expandStep)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let near = expandButtons.first { _, b in
            let c = CGPoint(x: b.frame.midX, y: b.frame.midY)
            return abs(p.x - c.x) < CanvasLayout.expandHoverDistance && abs(p.y - c.y) < CanvasLayout.expandHoverDistance
        }?.key
        guard near != hoverEdge else { return }
        hoverEdge = near
        for (edge, b) in expandButtons { b.animator().alphaValue = edge == near ? 1 : 0 }
    }

    override func mouseExited(with event: NSEvent) {
        hoverEdge = nil
        for b in expandButtons.values { b.animator().alphaValue = 0 }
    }

    // MARK: 그리기

    private var pixelated: CGImage? {
        if pixelatedDirty {
            pixelatedCache = Renderer.pixelated(state.base)
            pixelatedDirty = false
        }
        return pixelatedCache
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.canvas.setFill()
        bounds.fill()

        let s = displayScale, o = imageOrigin
        let imageRect = imageViewRect

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 8
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.set()
        NSColor.white.setFill()
        imageRect.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: imageRect).addClip()
        let t = NSAffineTransform()
        t.translateX(by: o.x, yBy: o.y)
        t.scale(by: s)
        t.concat()
        var drawState = state
        if let inProgress { drawState.annotations.append(inProgress) }
        let needsPix = drawState.annotations.contains { if case .pixelate = $0.shape { return true }; return false }
        Renderer.drawDocument(drawState, pixelated: needsPix ? pixelated : nil, pixelScale: pixelScale)
        NSGraphicsContext.restoreGraphicsState()

        if let sel = selectedAnnotation, editingTextID != sel.id {
            let r = viewRect(for: sel.bounds).insetBy(dx: -3, dy: -3)
            let path = NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3)
            path.lineWidth = 1.5
            path.setLineDash([5, 3], count: 2, phase: 0)
            NSColor.controlAccentColor.setStroke()
            path.stroke()
        }

        if tool == .crop, cropMode == .crop, let crop = cropRect {
            let cr = viewRect(for: crop)
            let dim = NSBezierPath(rect: imageRect)
            dim.append(NSBezierPath(rect: cr))
            dim.windingRule = .evenOdd
            Theme.cropDim.setFill()
            dim.fill()
            NSColor.white.withAlphaComponent(0.9).setStroke()
            let border = NSBezierPath(rect: cr.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            border.stroke()
            NSColor.white.setFill()
            for h in CropHandle.allCases { cropHandleRect(h, around: cr).fill() }
        }
    }

    /// 손잡이 사각형(보기 좌표). 모서리는 바깥쪽으로 걸친 정사각형, 변은 납작한 막대.
    func cropHandleRect(_ h: CropHandle, around cr: CGRect) -> CGRect {
        let p = h.point(in: cr)
        if h.isCorner {
            let k = CanvasLayout.cropCornerHandle
            return CGRect(x: h.x < 0 ? p.x - k + 2 : p.x - 2, y: h.y < 0 ? p.y - k + 2 : p.y - 2, width: k, height: k)
        }
        let e = CanvasLayout.cropEdgeHandle
        let size = h.x == 0 ? e : CGSize(width: e.height, height: e.width)
        let off: CGFloat = 1
        return CGRect(x: p.x - size.width / 2 + CGFloat(h.x) * off, y: p.y - size.height / 2 + CGFloat(h.y) * off,
                      width: size.width, height: size.height)
    }

    /// 보기 좌표의 점에 걸린 손잡이.
    func cropHandle(atView p: CGPoint) -> CropHandle? {
        guard let crop = cropRect else { return nil }
        let cr = viewRect(for: crop), hit = CanvasLayout.cropHandleHit
        return CropHandle.allCases.min { a, b in a.point(in: cr).distance(to: p) < b.point(in: cr).distance(to: p) }
            .flatMap { $0.point(in: cr).distance(to: p) <= hit ? $0 : nil }
    }

    private func viewRect(for r: CGRect) -> CGRect {
        CGRect(p1: toView(r.origin), p2: toView(CGPoint(x: r.maxX, y: r.maxY)))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: tool == .select ? .arrow : (tool == .text ? .iBeam : .crosshair))
    }

    // MARK: 마우스

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if textField != nil { commitText() }
        let p = point(for: event)
        dragOrigin = p
        lastDragPoint = p
        movingSelection = false

        // 어떤 도구든 이미 있는 주석을 누르면 고르고 옮긴다(Skitch 와 같다). 자르기·글자 도구는 제외.
        if tool != .crop, tool != .text, !event.modifierFlags.contains(.option), let hit = annotation(at: p) {
            selectedID = hit.id
            if event.clickCount == 2, hit.isText { beginTextEditing(existing: hit); return }
            moveStartState = state
            movingSelection = true
            needsDisplay = true
            return
        }

        switch tool {
        case .select:
            selectedID = nil
        case .text:
            if let hit = annotation(at: p), hit.isText {
                beginTextEditing(existing: hit)
            } else {
                beginTextEditing(at: p)
            }
        case .crop:
            guard cropMode == .crop else { break }
            cropDragStartRect = cropRect
            cropDragHandle = cropHandle(atView: convert(event.locationInWindow, from: nil))
        default:
            selectedID = nil
            inProgress = newAnnotation(from: p, to: p)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragOrigin else { return }
        var p = point(for: event)
        if event.modifierFlags.contains(.shift) { p = constrain(p, from: start) }
        if movingSelection {
            guard let id = selectedID, let last = lastDragPoint,
                  let idx = state.annotations.firstIndex(where: { $0.id == id }) else { return }
            state.annotations[idx] = state.annotations[idx].translated(dx: p.x - last.x, dy: p.y - last.y)
            lastDragPoint = p
            needsDisplay = true
            return
        }
        switch tool {
        case .select, .text:
            return
        case .crop:
            guard cropMode == .crop else { return }
            if let h = cropDragHandle, let r0 = cropDragStartRect {
                cropRect = h.resized(r0, to: p, within: fullImageRect)
            } else if start.distance(to: p) * displayScale >= CanvasLayout.cropMinDrag {
                cropRect = CGRect(p1: clampToImage(start), p2: clampToImage(p))
            }
        case .marker, .highlighter:
            if case let .marker(pts)? = inProgress?.shape { inProgress?.shape = .marker(pts + [p]) }
            if case let .highlighter(pts)? = inProgress?.shape { inProgress?.shape = .highlighter(pts + [p]) }
        default:
            inProgress = newAnnotation(from: start, to: p)
        }
        lastDragPoint = p
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragOrigin = nil; lastDragPoint = nil; moveStartState = nil; movingSelection = false; needsDisplay = true }
        if movingSelection {
            if let before = moveStartState, let start = dragOrigin, let last = lastDragPoint, start != last {
                pushUndo(before)
                onChange?()
            }
            return
        }
        switch tool {
        case .select, .text:
            break
        case .crop:
            if let r = cropRect, r.width < 1 || r.height < 1 { cropRect = cropDragStartRect ?? fullImageRect }
            cropDragHandle = nil
            cropDragStartRect = nil
        default:
            guard var a = inProgress, let start = dragOrigin else { return }
            inProgress = nil
            let end = point(for: event)
            let tiny = start.distance(to: end) < 3 * pixelScale
            if tiny {
                switch a.shape {
                case let .stamp(k, c, r, _):
                    a.shape = .stamp(k, c, r, nil) // 클릭만 하면 꼬리 없는 원
                case .marker, .highlighter:
                    break // 점 하나도 남긴다
                default:
                    return
                }
            }
            commit { $0.annotations.append(a) }
            selectedID = a.id
        }
    }

    private func constrain(_ p: CGPoint, from s: CGPoint) -> CGPoint {
        let dx = p.x - s.x, dy = p.y - s.y
        switch tool {
        case .arrow, .line, .stamp:
            // 45도 단위로 맞춘다
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            let len = (dx * dx + dy * dy).squareRoot()
            return CGPoint(x: s.x + cos(angle) * len, y: s.y + sin(angle) * len)
        case .rectangle, .roundedRectangle, .ellipse, .crop, .pixelate:
            let m = max(abs(dx), abs(dy))
            return CGPoint(x: s.x + (dx < 0 ? -m : m), y: s.y + (dy < 0 ? -m : m))
        default:
            return p
        }
    }

    private func newAnnotation(from a: CGPoint, to b: CGPoint) -> Annotation? {
        let r = CGRect(p1: a, p2: b)
        let shape: Shape
        switch tool {
        case .arrow: shape = .arrow(a, b)
        case .line: shape = .line(a, b)
        case .rectangle: shape = .rectangle(r)
        case .roundedRectangle: shape = .roundedRectangle(r)
        case .ellipse: shape = .ellipse(r)
        case .marker: shape = .marker([a])
        case .highlighter: shape = .highlighter([a])
        case .pixelate: shape = .pixelate(r)
        case .stamp: shape = .stamp(stampKind, a, Annotation.stampRadius(pixelScale: pixelScale), a == b ? nil : b)
        case .select, .text, .crop: return nil
        }
        return Annotation(shape: shape, color: color, width: strokeWidth)
    }

    private func annotation(at p: CGPoint) -> Annotation? {
        let tol = 6 / displayScale
        return state.annotations.reversed().first { $0.hitTest(p, tolerance: tol) }
    }

    private func clampToImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), imagePixelSize.width), y: min(max(p.y, 0), imagePixelSize.height))
    }

    // MARK: 텍스트

    private func beginTextEditing(at p: CGPoint, existing: Annotation? = nil, string: String = "") {
        editingTextID = existing?.id
        editingTextOrigin = p
        editingFontSize = fontSize
        if let existing, case let .text(_, _, fs) = existing.shape { editingFontSize = fs; color = existing.color }
        let field = NSTextField(string: string)
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.white.withAlphaComponent(0.85)
        field.focusRingType = .none
        field.textColor = color
        field.delegate = self
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        addSubview(field)
        textField = field
        positionTextField(field)
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    private func positionTextField(_ field: NSTextField) {
        let font = TextStyle.font(editingFontSize * displayScale)
        field.font = font
        let vp = toView(editingTextOrigin)
        let h = font.boundingRectForFont.height + 6
        field.frame = CGRect(x: vp.x, y: vp.y, width: max(220, imageViewRect.maxX - vp.x - 10), height: h)
    }

    private func beginTextEditing(existing a: Annotation) {
        guard case let .text(origin, string, _) = a.shape else { return }
        selectedID = a.id
        // 편집 중에는 원래 글을 숨긴다
        let before = state
        state.annotations.removeAll { $0.id == a.id }
        textUndoBase = before
        pendingTextAnnotation = a
        beginTextEditing(at: origin, existing: a, string: string)
    }

    private var textUndoBase: DocumentState?
    private var pendingTextAnnotation: Annotation?

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { commitText(); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { cancelText(); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if textField != nil { commitText() }
    }

    func commitText() {
        guard let field = textField else { return }
        textField = nil
        let string = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.delegate = nil
        field.removeFromSuperview()
        let base = textUndoBase ?? state
        let existing = pendingTextAnnotation
        textUndoBase = nil
        pendingTextAnnotation = nil
        let id = editingTextID
        editingTextID = nil

        if string.isEmpty {
            if existing != nil { pushUndo(base); onChange?() } // 기존 글을 지운 것
            selectedID = nil
        } else {
            var a = existing ?? Annotation(shape: .text(editingTextOrigin, string, editingFontSize), color: color, width: strokeWidth)
            a.shape = .text(editingTextOrigin, string, editingFontSize)
            if id != nil { a.color = color }
            pushUndo(base)
            state.annotations.append(a)
            selectedID = a.id
            onChange?()
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func cancelText() {
        guard let field = textField else { return }
        textField = nil
        field.delegate = nil
        field.removeFromSuperview()
        if let base = textUndoBase { state = base }
        textUndoBase = nil
        pendingTextAnnotation = nil
        editingTextID = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    var isEditingText: Bool { textField != nil }

    // MARK: 키보드

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        switch Int(event.keyCode) {
        case kVK_Delete, kVK_ForwardDelete:
            deleteSelected(); return
        case kVK_Escape:
            if tool == .crop { onCropCommand?(false); return }
            selectedID = nil
            onEscape?()
            needsDisplay = true; return
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if tool == .crop { onCropCommand?(true); return }
            if let sel = selectedAnnotation, sel.isText { beginTextEditing(existing: sel); return }
        case kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow:
            nudge(event); return
        default:
            break
        }
        // "캔버스에 입력하면 새 텍스트 만들기"가 켜져 있으면 글자 키로 바로 글을 쓴다.
        if flags.isEmpty, tool != .crop, DefaultsKey.typeToCreateText.bool, let chars = event.characters, Self.isPrintable(chars) {
            beginTypedText(chars); return
        }
        // 꺼져 있으면 한 글자 단축키로 도구를 고른다(한글 입력 상태에서도 되도록 키 위치로).
        if flags.isEmpty, !DefaultsKey.typeToCreateText.bool, let t = ToolKind.forKeyCode(Int(event.keyCode)) {
            onToolShortcut?(t); return
        }
        super.keyDown(with: event)
    }

    static func isPrintable(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        let functionKeys: ClosedRange<UInt32> = 0xF700...0xF8FF
        return s.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) && !functionKeys.contains($0.value) }
    }

    /// 입력으로 새 글 만들기: 마우스가 이미지 위면 그 자리, 아니면 보이는 이미지 가운데.
    func beginTypedText(_ chars: String) {
        guard textField == nil else { return }
        let image = imageViewRect
        var at: CGPoint
        if let w = window {
            let mouse = convert(w.mouseLocationOutsideOfEventStream, from: nil)
            let visible = visibleRect.intersection(image)
            if image.contains(mouse) && visibleRect.contains(mouse) {
                at = toImage(mouse)
            } else {
                at = toImage(CGPoint(x: visible.isNull ? image.midX : visible.midX, y: visible.isNull ? image.midY : visible.midY))
            }
        } else {
            at = CGPoint(x: imagePixelSize.width / 2, y: imagePixelSize.height / 2)
        }
        at = clampToImage(at)
        selectedID = nil
        beginTextEditing(at: at)
        textField?.currentEditor()?.insertText(chars)
    }

    private func nudge(_ event: NSEvent) {
        guard let id = selectedID, let idx = state.annotations.firstIndex(where: { $0.id == id }) else { return }
        let step = (event.modifierFlags.contains(.shift) ? 10 : 1) * pixelScale
        var dx: CGFloat = 0, dy: CGFloat = 0
        switch Int(event.keyCode) {
        case kVK_LeftArrow: dx = -step
        case kVK_RightArrow: dx = step
        case kVK_DownArrow: dy = step
        default: dy = -step
        }
        commit { $0.annotations[idx] = $0.annotations[idx].translated(dx: dx, dy: dy) }
    }

    // MARK: 편집 명령

    /// 입력 중인 글이 있으면 먼저 확정한다. 다른 편집 명령 앞에 부른다.
    func finishTextEditing() {
        if textField != nil { commitText() }
    }

    private func commit(_ change: (inout DocumentState) -> Void) {
        finishTextEditing()
        pushUndo(state)
        let oldSize = imagePixelSize
        change(&state)
        if imagePixelSize != oldSize { relayout() }
        needsDisplay = true
        onChange?()
    }

    private func pushUndo(_ s: DocumentState) {
        undoStack.append(s)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        // 입력 중이면 그 입력만 취소한다(앞의 변경까지 되돌리지 않는다).
        if textField != nil { cancelText(); return }
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(state)
        setState(prev)
    }

    func redo() {
        finishTextEditing()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(state)
        setState(next)
    }

    private func setState(_ s: DocumentState) {
        if s.base !== state.base { pixelatedDirty = true }
        let oldSize = imagePixelSize
        state = s
        if let id = selectedID, !s.annotations.contains(where: { $0.id == id }) { selectedID = nil }
        cropRect = tool == .crop ? CGRect(origin: .zero, size: CGSize(width: s.base.width, height: s.base.height)) : nil
        if imagePixelSize != oldSize { relayout() }
        needsDisplay = true
        onChange?()
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        commit { $0.annotations.removeAll { $0.id == id } }
        selectedID = nil
    }

    func clearAnnotations() {
        guard hasAnnotations else { return }
        commit { $0.annotations.removeAll() }
        selectedID = nil
    }

    /// 선택한 주석이 있으면 색을 바꾼다.
    func applyColor(_ c: NSColor) {
        color = c
        if textField != nil { textField?.textColor = c; return }
        guard let id = selectedID, let idx = state.annotations.firstIndex(where: { $0.id == id }) else { return }
        switch state.annotations[idx].shape {
        case .stamp, .pixelate: return
        default: commit { $0.annotations[idx].color = c }
        }
    }

    func applySize(_ index: Int) {
        sizeIndex = index
        if let field = textField {
            // 입력 중인 글의 크기를 바로 바꾼다.
            editingFontSize = fontSize
            positionTextField(field)
            return
        }
        guard let id = selectedID, let idx = state.annotations.firstIndex(where: { $0.id == id }) else { return }
        let a = state.annotations[idx]
        switch a.shape {
        case .stamp, .pixelate: return
        case let .text(o, s, _): commit { $0.annotations[idx].shape = .text(o, s, fontSize) }
        default: commit { $0.annotations[idx].width = strokeWidth }
        }
    }

    func applyStamp(_ kind: StampKind) {
        stampKind = kind
        guard let id = selectedID, let idx = state.annotations.firstIndex(where: { $0.id == id }),
              case let .stamp(_, c, r, tip) = state.annotations[idx].shape else { return }
        commit { $0.annotations[idx].shape = .stamp(kind, c, r, tip) }
    }

    func applyCrop() {
        finishTextEditing()
        guard let c = cropRect else { return }
        let r = CGRect(x: c.minX.rounded(), y: c.minY.rounded(), width: c.width.rounded(), height: c.height.rounded())
            .intersection(fullImageRect)
        guard r.width >= 1, r.height >= 1,
              let cropped = Renderer.cropped(state.base, to: r) else { cropRect = nil; return }
        commit {
            $0.base = cropped
            $0.annotations = $0.annotations.map { $0.translated(dx: -r.minX, dy: -r.minY) }
        }
        pixelatedDirty = true
        cropRect = nil
    }

    func cancelCrop() {
        cropRect = tool == .crop ? fullImageRect : nil
        resizePreview = 1
        needsDisplay = true
    }

    /// 띠의 숫자 칸에서 자르기 크기를 정한다(왼쪽 위는 그대로, 이미지 안으로).
    func setCropSize(width: CGFloat? = nil, height: CGFloat? = nil) {
        let r = cropRect ?? fullImageRect
        let w = min(max(1, width ?? r.width), imagePixelSize.width)
        let h = min(max(1, height ?? r.height), imagePixelSize.height)
        let x = min(r.minX, imagePixelSize.width - w), y = min(r.minY, imagePixelSize.height - h)
        cropRect = CGRect(x: x, y: y, width: w, height: h)
        needsDisplay = true
    }

    /// 자르기 영역이 이미지 전체면 자를 것이 없다.
    var cropIsWholeImage: Bool {
        guard let c = cropRect else { return true }
        return c.minX.rounded() == 0 && c.minY.rounded() == 0 && c.width.rounded() >= imagePixelSize.width && c.height.rounded() >= imagePixelSize.height
    }

    func resizeImage(scale: CGFloat) {
        finishTextEditing()
        guard scale > 0, scale != 1, let img = Renderer.resized(state.base, scale: scale) else { return }
        commit {
            $0.base = img
            $0.annotations = $0.annotations.map { $0.scaled(scale) }
        }
        pixelatedDirty = true
    }

    /// 사방에 여백을 더한다.
    func expandCanvas(points: Int) {
        let m = CGFloat(points) * pixelScale
        expand(insets: NSEdgeInsets(top: m, left: m, bottom: m, right: m))
    }

    /// 한 방향으로만 캔버스를 넓힌다.
    func expandCanvas(edge: CanvasEdge, points: CGFloat) {
        let m = (points * pixelScale).rounded()
        var insets = NSEdgeInsets()
        switch edge {
        case .top: insets.top = m
        case .bottom: insets.bottom = m
        case .left: insets.left = m
        case .right: insets.right = m
        }
        expand(insets: insets)
    }

    private func expand(insets: NSEdgeInsets) {
        finishTextEditing()
        guard let img = Renderer.expanded(state.base, insets: insets) else { return }
        commit {
            $0.base = img
            $0.annotations = $0.annotations.map { $0.translated(dx: insets.left, dy: insets.top) }
        }
        pixelatedDirty = true
    }

    /// 좌우 대칭.
    func flipHorizontal() {
        let w = imagePixelSize.width
        transformImage(Renderer.flippedHorizontally(state.base)) { CGPoint(x: w - $0.x, y: $0.y) }
    }

    /// 90도 회전.
    func rotate(clockwise: Bool) {
        let w = imagePixelSize.width, h = imagePixelSize.height
        transformImage(Renderer.rotated(state.base, clockwise: clockwise)) { p in
            clockwise ? CGPoint(x: h - p.y, y: p.x) : CGPoint(x: p.y, y: w - p.x)
        }
    }

    private func transformImage(_ image: CGImage?, _ f: @escaping (CGPoint) -> CGPoint) {
        finishTextEditing()
        guard let image else { return }
        cropRect = nil
        commit {
            $0.base = image
            $0.annotations = $0.annotations.map { $0.transformed(f) }
        }
        pixelatedDirty = true
    }

    /// 자동 시험용: 주석을 직접 넣는다.
    func addAnnotations(_ list: [Annotation]) {
        commit { $0.annotations.append(contentsOf: list) }
    }

    /// 다른 곳에서 복사한 주석을 조금 옮겨 넣는다.
    func paste(annotation a: Annotation) {
        var copy = a.translated(dx: 12 * pixelScale, dy: 12 * pixelScale)
        copy.id = UUID()
        commit { $0.annotations.append(copy) }
        selectedID = copy.id
    }

    func flattened() -> CGImage? {
        if textField != nil { commitText() }
        return Renderer.flatten(state, pixelScale: pixelScale)
    }

    private func toolChanged(from old: ToolKind) {
        if textField != nil { commitText() }
        if old != .crop, tool == .crop {
            cropMode = .crop
            resizePreview = 1
            cropRect = fullImageRect
            relayout()
        } else if old == .crop, tool != .crop {
            cropRect = nil
            cropMode = .crop
            resizePreview = 1
            relayout()
        }
        expandButtons.values.forEach { $0.isHidden = tool == .crop }
        if tool != .select { selectedID = nil }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        onToolChange?()
    }

    // MARK: 파일 끌어 놓기

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSource as? DragTabView == nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingSource as? DragTabView == nil,
              let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] else { return false }
        urls.forEach { onOpenImage?($0) }
        return !urls.isEmpty
    }
}
