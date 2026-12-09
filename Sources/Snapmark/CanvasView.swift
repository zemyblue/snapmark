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
    private(set) var pixelScale: CGFloat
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
    /// 편집 중인 글의 줄바꿈 폭(픽셀). nil 이면 글에 맞춤.
    private var editingWrap: CGFloat?
    /// 편집 중 양 끝 막대와 손잡이.
    private var editHandles: [TextHandleView] = []
    private var textDrag: TextDrag?
    private var shapeDrag: ShapeDrag?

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
    /// 누름을 다른 곳에서 먼저 쓰면 true(예: 열린 하위 열 닫기). 그 누름으로는 그리지 않는다.
    var onMouseDownIntercept: (() -> Bool)?
    private var swallowingClick = false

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

    /// 고르기를 푼다.
    func clearSelection() { selectedID = nil }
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
        cursor(for: cursorKind(atView: p)).set()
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
            pixelatedCache = Renderer.pixelated(state.base, pixelScale: pixelScale)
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
        Renderer.drawDocument(drawState, pixelated: needsPix ? pixelated : nil, pixelScale: pixelScale,
                              selectedID: editingTextID == nil ? selectedID : nil, editingStampID: stampEditID)
        NSGraphicsContext.restoreGraphicsState()

        if let sel = selectedAnnotation, editingTextID != sel.id, let r = selectedTextRect {
            _ = sel
            let border = NSBezierPath(rect: r)
            border.lineWidth = TextBoxLayout.selectionLineWidth
            Theme.textBoxSelection.setStroke()
            border.stroke()
            TextBoxArt.drawHalfHandle(center: CGPoint(x: r.minX, y: r.midY), outward: -1)
            TextBoxArt.drawHalfHandle(center: CGPoint(x: r.maxX, y: r.midY), outward: 1)
            let d = TextBoxLayout.cornerDotRadius
            Theme.textBoxBar.setFill()
            NSBezierPath(ovalIn: CGRect(x: r.maxX - d, y: r.maxY - d, width: d * 2, height: d * 2)).fill()
        } else if let sel = selectedAnnotation, editingTextID != sel.id, tool != .crop {
            drawEditHandles(for: sel)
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
        addCursorRect(bounds, cursor: cursor(for: .tool))
    }

    /// 보기 좌표의 점에서 보일 커서. Skitch 처럼 고른 주석의 손잡이와 선 위에서는 네 방향 이동 커서.
    func cursorKind(atView p: CGPoint) -> CanvasCursor {
        guard tool != .crop, textField == nil, let sel = selectedAnnotation, !sel.isText else { return .tool }
        if editHandlePoints().contains(where: { $0.1.distance(to: p) <= EditHandleLayout.hit }) { return .move }
        return sel.hitTest(toImage(p), tolerance: 4 * pixelScale) ? .move : .tool
    }

    private func cursor(for kind: CanvasCursor) -> NSCursor {
        switch kind {
        case .move: return CanvasCursor.moveCursor
        case .tool: return tool == .select ? .arrow : (tool == .text ? .iBeam : .crosshair)
        }
    }

    // MARK: 마우스

    override func mouseDown(with event: NSEvent) {
        swallowingClick = onMouseDownIntercept?() ?? false
        if swallowingClick { return }
        if stampField != nil { commitStampText() }
        window?.makeFirstResponder(self)
        if textField != nil { commitText() }
        if let sel = selectedAnnotation, sel.isStamp, let badge = stampBadgeRect, badge.contains(convert(event.locationInWindow, from: nil)) {
            beginStampTextEditing(sel)
            return
        }
        let p = point(for: event)
        if let h = selectedTextHandle(atView: convert(event.locationInWindow, from: nil)) {
            beginTextDrag(h, at: p)
            return
        }
        if let h = editHandle(atView: convert(event.locationInWindow, from: nil)), let sel = selectedAnnotation {
            shapeDrag = ShapeDrag(handle: h, start: sel, undo: state, moved: false)
            return
        }
        dragOrigin = p
        lastDragPoint = p
        movingSelection = false

        // 어떤 도구든 이미 있는 주석을 누르면 고르고 옮긴다(Skitch 와 같다). 자르기·글자 도구는 제외.
        if tool != .crop, tool != .text, !event.modifierFlags.contains(.option), let hit = annotation(at: p) {
            selectedID = hit.id
            if event.clickCount == 2, hit.isText { beginTextEditing(existing: hit); return }
            if event.clickCount == 2, hit.isStamp { beginStampTextEditing(hit); return }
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
        if swallowingClick { return }
        if textDrag != nil { updateTextDrag(point(for: event)); return }
        if let d = shapeDrag {
            guard let idx = state.annotations.firstIndex(where: { $0.id == d.start.id }) else { return }
            state.annotations[idx] = d.start.moving(d.handle, to: point(for: event), keepShape: event.modifierFlags.contains(.shift))
            shapeDrag?.moved = true
            needsDisplay = true
            return
        }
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
        if swallowingClick { swallowingClick = false; return }
        if textDrag != nil { finishTextDrag(); return }
        if let d = shapeDrag {
            shapeDrag = nil
            if d.moved { pushUndo(d.undo); onChange?() }
            needsDisplay = true
            return
        }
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
        case .stamp:
            // Skitch: 끌면 그 방향으로 정해진 길이의 꼬리가 붙는다(끈 거리로 길어지지 않는다).
            let r = Annotation.stampRadius(pixelScale: pixelScale)
            shape = .stamp(stampKind, a, r, a.distance(to: b) < r * 0.5 ? nil : EditStyle.tailTip(center: a, radius: r, toward: b))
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
        editingWrap = nil
        if let existing, case let .text(_, _, fs, wrap) = existing.shape { editingFontSize = fs; editingWrap = wrap; color = existing.color }
        let field = NSTextField(string: string)
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = Theme.textBoxFill
        field.focusRingType = .none
        field.textColor = color
        field.delegate = self
        field.usesSingleLineMode = false
        field.maximumNumberOfLines = 0
        field.lineBreakMode = .byWordWrapping
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        addSubview(field)
        textField = field
        editHandles = [TextHandle.left, .right].map { h in
            let v = TextHandleView(handle: h, canvas: self)
            addSubview(v)
            return v
        }
        positionTextField(field)
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    /// 입력 칸을 글 상자 크기에 맞춘다. 글에 맞춤이면 치는 대로 늘고, 폭이 있으면 그 폭에서 줄을 나눈다.
    private func positionTextField(_ field: NSTextField) {
        let s = displayScale
        let font = TextStyle.font(editingFontSize * s)
        field.font = font
        let size = TextStyle.boxSize(editingString, fontSize: editingFontSize, wrap: editingWrap)
        let vp = toView(editingTextOrigin)
        let inset = TextBoxLayout.fieldInset
        let caret = editingWrap == nil ? TextBoxLayout.caretRoom : 0
        field.frame = CGRect(x: vp.x - inset, y: vp.y,
                             width: size.width * s + inset * 2 + caret,
                             height: max(size.height * s, font.boundingRectForFont.height) + TextBoxLayout.fieldExtraHeight)
        let w = TextBoxLayout.barWidth + TextBoxLayout.handleRadius + TextBoxLayout.handleLineWidth
        for v in editHandles {
            let x = v.handle == .left ? field.frame.minX - w : field.frame.maxX
            v.frame = CGRect(x: x, y: field.frame.minY, width: w, height: field.frame.height)
            v.needsDisplay = true
        }
    }

    /// 입력 중인 글(입력 칸의 편집기 내용).
    private var editingString: String {
        guard let field = textField else { return "" }
        return (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
    }

    /// 입력 칸(보기 좌표). 시험에서 손잡이 위치를 잡을 때 쓴다.
    var textFieldFrame: CGRect? { textField?.frame }
    var textHandleFrames: [TextHandle: CGRect] {
        Dictionary(uniqueKeysWithValues: editHandles.map { ($0.handle, $0.frame) })
    }

    func controlTextDidChange(_ obj: Notification) {
        if let f = stampField, obj.object as? NSTextField === f { updateStampEditing(); return }
        textField.map { positionTextField($0) }
        needsDisplay = true
    }

    private func removeEditHandles() {
        editHandles.forEach { $0.removeFromSuperview() }
        editHandles = []
    }

    // MARK: 스탬프 글

    private var stampField: NSTextField?
    private(set) var stampEditID: UUID?
    private var stampUndoBase: DocumentState?

    /// 고른 스탬프 옆 "a" 단추(보기 좌표). Skitch: 둘레 원 바깥, 꼬리 반대쪽 옆.
    var stampBadgeRect: CGRect? {
        guard tool != .crop, let sel = selectedAnnotation, case let .stamp(_, c, r, tip) = sel.shape else { return nil }
        let cv = toView(c), ringR = r * EditStyle.ringFactor * displayScale
        let left = (tip?.x ?? c.x + 1) >= c.x
        let w = StampBadge.size.width, h = StampBadge.size.height
        let x = left ? cv.x - ringR - w + StampBadge.overlap : cv.x + ringR - StampBadge.overlap
        return CGRect(x: x, y: cv.y - h / 2, width: w, height: h)
    }

    /// 스탬프 글 입력을 시작한다. 처음 글은 스탬프 이름이고 모두 골라 둔다(치면 바뀜).
    func beginStampTextEditing(_ a: Annotation) {
        guard a.isStamp else { return }
        selectedID = a.id
        stampEditID = a.id
        stampUndoBase = state
        let initial = a.stampText ?? stampLabel(a)
        if let i = state.annotations.firstIndex(where: { $0.id == a.id }) { state.annotations[i].stampText = initial }
        let field = NSTextField(string: initial)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = .white
        field.delegate = self
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        addSubview(field)
        stampField = field
        positionStampField()
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        needsDisplay = true
    }

    private func stampLabel(_ a: Annotation) -> String {
        if case let .stamp(k, _, _, _) = a.shape { return k.label }
        return ""
    }

    private var stampEditingString: String {
        guard let f = stampField else { return "" }
        return (f.currentEditor() as? NSTextView)?.string ?? f.stringValue
    }

    private func updateStampEditing() {
        guard let id = stampEditID, let i = state.annotations.firstIndex(where: { $0.id == id }) else { return }
        state.annotations[i].stampText = stampEditingString
        positionStampField()
        needsDisplay = true
    }

    private func positionStampField() {
        guard let f = stampField, let id = stampEditID, let a = state.annotations.first(where: { $0.id == id }),
              case let .stamp(_, c, r, _) = a.shape else { return }
        let s = displayScale
        f.font = NSFont.systemFont(ofSize: StampLabel.font(radius: r).pointSize * s, weight: .medium)
        let lay = StampLabel.layout(center: c, radius: r, text: stampEditingString)
        let o = toView(lay.textRect.origin)
        f.frame = CGRect(x: o.x - 2, y: o.y - 1, width: lay.textRect.width * s + 24, height: lay.textRect.height * s + 2)
    }

    /// 입력 칸(보기 좌표). 시험용.
    var stampFieldFrame: CGRect? { stampField?.frame }

    /// 스탬프 글을 확정한다. 비우면 띠를 없앤다. 되돌리기 한 번으로 이전 글로 돌아간다.
    func commitStampText() {
        guard let f = stampField, let id = stampEditID else { return }
        let text = stampEditingString.trimmingCharacters(in: .whitespacesAndNewlines)
        stampField = nil
        f.delegate = nil
        f.removeFromSuperview()
        stampEditID = nil
        let base = stampUndoBase
        stampUndoBase = nil
        if let i = state.annotations.firstIndex(where: { $0.id == id }) {
            state.annotations[i].stampText = text.isEmpty ? nil : text
            let before = base?.annotations.first { $0.id == id }?.stampText
            if before != state.annotations[i].stampText, let base { pushUndo(base); onChange?() }
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    // MARK: 주석 손잡이

    /// 고른 주석(글 제외)의 손잡이 자리(보기 좌표).
    func editHandlePoints() -> [(EditHandle, CGPoint)] {
        guard tool != .crop, let sel = selectedAnnotation, !sel.isText else { return [] }
        return sel.editHandles.map { ($0.0, toView($0.1)) }
    }

    func editHandlePoint(_ h: EditHandle) -> CGPoint? { editHandlePoints().first { $0.0 == h }?.1 }

    private func editHandle(atView p: CGPoint) -> EditHandle? {
        editHandlePoints()
            .filter { $0.1.distance(to: p) <= EditHandleLayout.hit }
            .min { $0.1.distance(to: p) < $1.1.distance(to: p) }?.0
    }

    /// Skitch 처럼 모양을 따라 파란 선을 겹쳐 그리고, 손잡이 자리에 파란 점을 찍는다.
    private func drawEditHandles(for a: Annotation) {
        if let path = a.selectionPath(pixelScale: pixelScale) {
            NSGraphicsContext.saveGraphicsState()
            let t = NSAffineTransform()
            t.translateX(by: imageOrigin.x, yBy: imageOrigin.y)
            t.scale(by: displayScale)
            let p = t.transform(path)
            p.lineWidth = a.isStamp ? EditHandleLayout.ringLineWidth : EditHandleLayout.lineWidth
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            Theme.editHandleLine.setStroke()
            p.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
        if a.isStamp, stampField == nil, let badge = stampBadgeRect { StampBadge.draw(in: badge) }
        // 파란 점과 바깥 흰 테두리(Skitch: 지름 12pt + 흰 2pt)
        let r = EditHandleLayout.radius, ring = EditHandleLayout.ringWidth
        for (_, p) in editHandlePoints() {
            NSColor.white.setFill()
            NSBezierPath(ovalIn: CGRect(x: p.x - r - ring, y: p.y - r - ring, width: (r + ring) * 2, height: (r + ring) * 2)).fill()
            Theme.editHandleFill.setFill()
            NSBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)).fill()
        }
    }

    // MARK: 글 상자 손잡이

    /// 고른 글을 두르는 사각형(보기 좌표). 글이 아니거나 편집 중이면 nil.
    var selectedTextRect: CGRect? {
        guard tool != .crop, let sel = selectedAnnotation, editingTextID != sel.id, let box = sel.textBox else { return nil }
        return viewRect(for: box.insetBy(dx: -sel.textPad, dy: -sel.textPad)).insetBy(dx: -TextBoxLayout.selectionPad, dy: -TextBoxLayout.selectionPad)
    }

    /// 고른 글의 손잡이 가운데(보기 좌표).
    func selectedTextHandlePoint(_ h: TextHandle) -> CGPoint? {
        guard let r = selectedTextRect else { return nil }
        switch h {
        case .left: return CGPoint(x: r.minX, y: r.midY)
        case .right: return CGPoint(x: r.maxX, y: r.midY)
        case .corner: return CGPoint(x: r.maxX, y: r.maxY)
        }
    }

    private func selectedTextHandle(atView p: CGPoint) -> TextHandle? {
        TextHandle.allCases.first { h in
            selectedTextHandlePoint(h).map { $0.distance(to: p) <= TextBoxLayout.handleHit } ?? false
        }
    }

    /// 손잡이 끌기 시작. 편집 중이면 입력 칸의 글, 아니면 고른 글을 바꾼다.
    func beginTextDrag(_ h: TextHandle, at p: CGPoint) {
        if textField != nil {
            textDrag = TextDrag(handle: h, start: p, last: p, origin: editingTextOrigin, fontSize: editingFontSize, wrap: editingWrap,
                                box: TextStyle.boxSize(editingString, fontSize: editingFontSize, wrap: editingWrap), undo: nil)
        } else if let sel = selectedAnnotation, case let .text(o, str, fs, wrap) = sel.shape {
            textDrag = TextDrag(handle: h, start: p, last: p, origin: o, fontSize: fs, wrap: wrap,
                                box: TextStyle.boxSize(str, fontSize: fs, wrap: wrap), undo: state)
        }
    }

    func updateTextDrag(_ p: CGPoint) {
        guard var d = textDrag else { return }
        d.last = p
        textDrag = d
        let dx = p.x - d.start.x, dy = p.y - d.start.y
        var origin = d.origin, fs = d.fontSize, wrap = d.wrap
        let minW = d.fontSize * TextBoxLayout.minWrapEms
        switch d.handle {
        case .right:
            wrap = max(minW, d.box.width + dx)
        case .left:
            let w = max(minW, d.box.width - dx)
            origin.x = d.origin.x + d.box.width - w
            wrap = w
        case .corner:
            // 상자 가로·세로 늘어난 비율의 평균만큼 글자와 폭을 함께 키운다.
            let k = ((d.box.width + dx) / max(d.box.width, 1) + (d.box.height + dy) / max(d.box.height, 1)) / 2
            let lo = TextBoxLayout.minFontSize * pixelScale / d.fontSize, hi = TextBoxLayout.maxFontSize * pixelScale / d.fontSize
            let kk = min(max(k, lo), hi)
            fs = d.fontSize * kk
            wrap = d.wrap.map { $0 * kk }
        }
        if let field = textField {
            editingTextOrigin = origin
            editingFontSize = fs
            editingWrap = wrap
            positionTextField(field)
        } else if let id = selectedID, let idx = state.annotations.firstIndex(where: { $0.id == id }),
                  case let .text(_, str, _, _) = state.annotations[idx].shape {
            state.annotations[idx].shape = .text(origin, str, fs, wrap)
        }
        needsDisplay = true
    }

    func finishTextDrag() {
        guard let d = textDrag else { return }
        textDrag = nil
        if let field = textField {
            if window?.firstResponder !== field.currentEditor() { window?.makeFirstResponder(field) }
        } else if let undo = d.undo, d.last != d.start {
            pushUndo(undo)
            onChange?()
        }
        needsDisplay = true
    }

    private func beginTextEditing(existing a: Annotation) {
        guard case let .text(origin, string, _, _) = a.shape else { return }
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
        if control === stampField {
            // 스탬프 글은 한 줄: Return·Esc 모두 확정
            if commandSelector == #selector(NSResponder.insertNewline(_:)) || commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                commitStampText(); return true
            }
            return false
        }
        // Skitch 처럼 Return 은 줄바꿈, Esc 는 확정.
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { textView.insertNewlineIgnoringFieldEditor(nil); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { commitText(); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if let f = stampField, obj.object as? NSTextField === f { commitStampText(); return }
        if textField != nil { commitText() }
    }

    func commitText() {
        guard let field = textField else { return }
        let string = editingString.trimmingCharacters(in: .whitespacesAndNewlines)
        textField = nil
        textDrag = nil
        removeEditHandles()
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
            let shape = Shape.text(editingTextOrigin, string, editingFontSize, editingWrap)
            var a = existing ?? Annotation(shape: shape, color: color, width: strokeWidth)
            a.shape = shape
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
        textDrag = nil
        removeEditHandles()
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

    /// 같은 창에 새 이미지를 불러온다. 주석과 실행 취소 기록을 비우고 창에 맞춰 보여 준다.
    func load(image: CGImage, pixelScale: CGFloat) {
        cancelText()
        inProgress = nil
        dragOrigin = nil
        moveStartState = nil
        movingSelection = false
        lastDragPoint = nil
        selectedID = nil
        undoStack.removeAll()
        redoStack.removeAll()
        self.pixelScale = pixelScale
        pixelatedCache = nil
        setState(DocumentState(base: image, annotations: []))
        zoom = nil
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
        case let .text(o, s, _, wrap): commit { $0.annotations[idx].shape = .text(o, s, fontSize, wrap) }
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
        // 창은 하나만 쓰므로 첫 이미지만 이 창에 연다.
        guard let url = urls.first else { return false }
        DispatchQueue.main.async { [weak self] in self?.onOpenImage?(url) }  // 끌기가 끝난 뒤에 확인 창을 띄운다
        return true
    }
}

// MARK: - 글 상자 손잡이

/// 글 상자 손잡이: 양 옆은 줄바꿈 폭, 오른쪽 아래 점은 글자 크기.
enum TextHandle: CaseIterable {
    case left, right, corner
}

/// 주석 손잡이 끌기: 처음 주석과 되돌릴 상태.
struct ShapeDrag {
    let handle: EditHandle
    let start: Annotation
    let undo: DocumentState
    var moved: Bool
}

/// 손잡이 끌기 중 처음 값.
struct TextDrag {
    let handle: TextHandle
    let start: CGPoint
    var last: CGPoint
    let origin: CGPoint
    let fontSize: CGFloat
    let wrap: CGFloat?
    let box: CGSize
    /// 고른 글을 바꿀 때 되돌릴 상태. 편집 중이면 nil(확정할 때 한 번에 되돌린다).
    let undo: DocumentState?
}

enum TextBoxArt {
    /// 바깥쪽으로 볼록한 반원 손잡이(흰 바탕, 파란 테두리). outward: -1 왼쪽, 1 오른쪽.
    static func drawHalfHandle(center c: CGPoint, outward: CGFloat) {
        let r = TextBoxLayout.handleRadius
        let path = NSBezierPath()
        path.appendArc(withCenter: c, radius: r, startAngle: outward < 0 ? 90 : -90, endAngle: outward < 0 ? 270 : 90)
        path.close()
        Theme.textBoxHandleFill.setFill()
        path.fill()
        path.lineWidth = TextBoxLayout.handleLineWidth
        Theme.textBoxBar.setStroke()
        path.stroke()
    }
}

/// 편집 중 글 상자 양 끝의 막대와 반원 손잡이. 눌러도 입력 칸의 초점을 빼앗지 않는다.
final class TextHandleView: NSView {
    let handle: TextHandle
    private weak var canvas: CanvasView?

    init(handle: TextHandle, canvas: CanvasView) {
        self.handle = handle
        self.canvas = canvas
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let b = TextBoxLayout.barWidth
        let bar = handle == .left ? CGRect(x: bounds.maxX - b, y: 0, width: b, height: bounds.height)
                                  : CGRect(x: 0, y: 0, width: b, height: bounds.height)
        Theme.textBoxBar.setFill()
        bar.fill()
        let c = CGPoint(x: handle == .left ? bar.minX : bar.maxX, y: bounds.midY)
        TextBoxArt.drawHalfHandle(center: c, outward: handle == .left ? -1 : 1)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    private func imagePoint(_ e: NSEvent) -> CGPoint? {
        guard let canvas else { return nil }
        return canvas.toImage(canvas.convert(e.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) { if let p = imagePoint(event) { canvas?.beginTextDrag(handle, at: p) } }
    override func mouseDragged(with event: NSEvent) { if let p = imagePoint(event) { canvas?.updateTextDrag(p) } }
    override func mouseUp(with event: NSEvent) { canvas?.finishTextDrag() }
}

/// 캔버스 커서 종류.
enum CanvasCursor {
    case tool, move

    /// 네 방향 이동 커서(macOS 14 에는 기본 제공이 없어 SF Symbol 로 그린다).
    @MainActor static let moveCursor: NSCursor = {
        let size = NSSize(width: 22, height: 22)
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .bold)
        guard let symbol = NSImage(systemSymbolName: CursorArt.moveSymbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return .openHand }
        let image = NSImage(size: size, flipped: false) { r in
            let s = symbol.size
            let base = CGRect(x: (r.width - s.width) / 2, y: (r.height - s.height) / 2, width: s.width, height: s.height)
            // 흰 테두리(사방으로 1pt 밀어 그림) 위에 검은 화살표
            for (dx, dy) in [(-1.2, 0.0), (1.2, 0.0), (0.0, -1.2), (0.0, 1.2), (-0.9, -0.9), (0.9, 0.9), (-0.9, 0.9), (0.9, -0.9)] {
                CursorArt.tinted(symbol, .white).draw(in: base.offsetBy(dx: dx, dy: dy))
            }
            CursorArt.tinted(symbol, .black).draw(in: base)
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: size.width / 2, y: size.height / 2))
    }()
}

enum CursorArt {
    static let moveSymbol = "arrow.up.and.down.and.arrow.left.and.right"

    static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { r in
            image.draw(in: r)
            color.set()
            r.fill(using: .sourceAtop)
            return true
        }
    }
}

/// 고른 스탬프 옆 "a" 단추 그림(Skitch: 어두운 반 알약, 흰 a, 약 32×30pt).
enum StampBadge {
    static let size = CGSize(width: 32, height: 30)
    /// 둘레 원에 겹치는 폭.
    static let overlap: CGFloat = 2
    static let fill = NSColor(white: 0.18, alpha: 1)

    static func draw(in r: CGRect) {
        fill.setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        let a = NSAttributedString(string: "a", attributes: [.font: NSFont.systemFont(ofSize: 19, weight: .heavy), .foregroundColor: NSColor.white])
        let s = a.size()
        a.draw(at: CGPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
    }
}
