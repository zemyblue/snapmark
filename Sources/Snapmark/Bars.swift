import AppKit

// MARK: - 위 막대

/// 제목 줄 아래 42pt 막대(제목 줄 28pt 배경까지 함께 칠한다). NSToolbar 를 쓰지 않는다.
final class TopBarView: NSView {
    let saveButton: DrawnButton
    let captureButton: DrawnButton
    let captureMenuButton: DrawnButton
    let shareButton: DrawnButton
    let trashButton: DrawnButton
    private let separator = ColoredView(color: NSColor(white: 0.12, alpha: 1))
    private let captureBackground = CapturePillView()

    init(target: AnyObject) {
        saveButton = DrawnButton(help: AXHelp.save, target: target, action: #selector(EditorWindowController.saveDocument(_:)))
        captureButton = DrawnButton(help: AXHelp.capture, target: target, action: #selector(EditorWindowController.captureFromBar(_:)))
        captureMenuButton = DrawnButton(help: AXHelp.captureMenu, target: target, action: #selector(EditorWindowController.showCapturePopover(_:)))
        shareButton = DrawnButton(help: AXHelp.share, target: target, action: #selector(EditorWindowController.showSharePicker(_:)))
        trashButton = DrawnButton(help: AXHelp.trash, target: target, action: #selector(EditorWindowController.trashNote(_:)))
        super.init(frame: .zero)
        saveButton.setAccessibilityLabel(AXHelp.save)
        saveButton.drawer = { _, r in
            IconArt.grid(in: CGRect(x: 4, y: r.midY - 6, width: 12, height: 12), color: NSColor(white: 0.12, alpha: 1))
            let attr = TopBarView.saveTitle
            attr.draw(at: CGPoint(x: 24, y: r.midY - attr.size().height / 2))
        }
        captureButton.setAccessibilityLabel(AXHelp.capture)
        captureButton.drawer = { _, r in
            IconArt.captureArea(in: CGRect(x: 8, y: r.midY - 7, width: 13, height: 12), color: NSColor(white: 0.25, alpha: 1))
            let attr = NSAttributedString(string: AXHelp.capture, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: Theme.captureButtonText])
            attr.draw(at: CGPoint(x: 31, y: r.midY - attr.size().height / 2))
        }
        captureMenuButton.drawer = { _, r in
            IconArt.downTriangle(center: CGPoint(x: r.midX, y: r.midY), width: 7, color: NSColor(white: 0.35, alpha: 1))
        }
        shareButton.drawer = { _, r in
            IconArt.symbol("square.and.arrow.up", in: r, color: NSColor(white: 0.42, alpha: 1), pointSize: 14)
        }
        trashButton.drawer = { _, r in
            IconArt.symbol("trash", in: r, color: NSColor(white: 0.42, alpha: 1), pointSize: 14)
        }
        for v in [captureBackground, saveButton, captureButton, captureMenuButton, shareButton, separator, trashButton] as [NSView] {
            addSubview(v)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    static let saveTitle = NSAttributedString(string: AXHelp.save, attributes: [
        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: Theme.barTextBright])

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func layout() {
        super.layout()
        let y = WindowLayout.titlebarHeight, h = WindowLayout.topBarHeight, w = bounds.width
        saveButton.frame = CGRect(x: TopBarLayout.saveX, y: y, width: 24 + TopBarView.saveTitle.size().width.rounded(.up) + 8, height: h)
        let groupW = TopBarLayout.captureButton.width + TopBarLayout.captureArrow.width
        let gx = ((w - groupW) / 2).rounded()
        captureButton.frame = CGRect(x: gx, y: y + TopBarLayout.captureButtonY,
                                     width: TopBarLayout.captureButton.width, height: TopBarLayout.captureButton.height)
        captureMenuButton.frame = CGRect(x: gx + TopBarLayout.captureButton.width, y: y + TopBarLayout.captureArrowY,
                                         width: TopBarLayout.captureArrow.width, height: TopBarLayout.captureArrow.height)
        captureBackground.frame = CGRect(x: gx, y: y + TopBarLayout.captureButtonY, width: groupW, height: TopBarLayout.captureButton.height)
        captureBackground.dividerX = TopBarLayout.captureButton.width
        let iw = TopBarLayout.iconButtonWidth
        trashButton.frame = CGRect(x: w - TopBarLayout.rightInset - iw, y: y, width: iw, height: h)
        separator.frame = CGRect(x: trashButton.frame.minX - TopBarLayout.separatorWidth + 1, y: y + 9, width: 1, height: h - 18)
        shareButton.frame = CGRect(x: trashButton.frame.minX - TopBarLayout.separatorWidth - iw, y: y, width: iw, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.topBar.setFill()
        bounds.fill()
        NSColor(white: 0.10, alpha: 1).setFill()
        CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

/// 화면 캡처 버튼 바탕(밝은 회색 둥근 막대, ▾ 앞에 구분선).
final class CapturePillView: NSView {
    var dividerX: CGFloat = 85 { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        NSGradient(starting: Theme.captureButtonTop, ending: Theme.captureButtonBottom)?.draw(in: path, angle: 90)
        NSColor(white: 0.55, alpha: 1).setStroke()
        path.lineWidth = 0.5
        path.stroke()
        NSColor(white: 0.55, alpha: 1).setFill()
        CGRect(x: dividerX, y: 4, width: 1, height: bounds.height - 8).fill()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// "▾" 말풍선 내용(어두운 회색, 아이콘 + 글).
final class CapturePopoverController: NSViewController {
    var onSelect: ((CapturePopoverItem) -> Void)?

    override func loadView() {
        let rowH: CGFloat = 34, width: CGFloat = 250, pad: CGFloat = 10
        let items = CapturePopoverItem.allCases
        let v = FlippedView(frame: CGRect(x: 0, y: 0, width: width, height: CGFloat(items.count) * rowH + pad * 2))
        for (i, item) in items.enumerated() {
            let b = DrawnButton(help: item.label, target: self, action: #selector(pressed(_:)))
            b.tag = item.rawValue
            b.setAccessibilityLabel(item.label)
            b.drawer = { btn, r in
                if btn.isHighlighted { NSColor(white: 1, alpha: 0.12).setFill(); NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill() }
                IconArt.symbol(Self.symbolName(item), in: CGRect(x: 12, y: 0, width: 26, height: r.height), color: .white, pointSize: 16)
                let attr = NSAttributedString(string: item.label, attributes: [
                    .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.white])
                attr.draw(at: CGPoint(x: 48, y: r.midY - attr.size().height / 2))
            }
            b.frame = CGRect(x: 6, y: pad + CGFloat(i) * rowH, width: width - 12, height: rowH)
            v.addSubview(b)
        }
        view = v
    }

    static func symbolName(_ item: CapturePopoverItem) -> String {
        switch item {
        case .fullScreen: return "arrow.up.left.and.arrow.down.right"
        case .area: return "crop"
        case .timed: return "timer"
        case .open: return "folder.fill"
        case .blank: return "doc.fill"
        }
    }

    @objc private func pressed(_ sender: NSButton) {
        guard let item = CapturePopoverItem(rawValue: sender.tag) else { return }
        onSelect?(item)
    }
}

// MARK: - 아래 막대

/// 아래 32pt 막대: 배율, 이름, 형식, 픽셀 크기. 가운데 끌어내기 탭은 별도 창이다.
final class BottomBarView: NSView {
    let zoomButton: BarTextButton
    let nameButton: BarTextButton
    let formatButton: BarTextButton
    let sizeLabel = NSTextField(labelWithString: "")
    private(set) var nameField: NSTextField?
    var onRename: ((String) -> Void)?

    init(target: AnyObject) {
        zoomButton = BarTextButton(target: target, action: #selector(EditorWindowController.showZoomMenu(_:)), arrow: true)
        nameButton = BarTextButton(target: nil, action: nil, arrow: false)
        formatButton = BarTextButton(target: target, action: #selector(EditorWindowController.showFormatMenu(_:)), arrow: true)
        super.init(frame: .zero)
        nameButton.target = self
        nameButton.action = #selector(beginRename(_:))
        sizeLabel.font = .systemFont(ofSize: 11)
        sizeLabel.textColor = Theme.barText
        sizeLabel.alignment = .right
        for v in [zoomButton, nameButton, formatButton, sizeLabel] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let y = BottomBarLayout.controlY, h = BottomBarLayout.controlHeight
        zoomButton.frame = CGRect(x: BottomBarLayout.zoomX, y: y, width: zoomButton.fittingWidth, height: h)
        nameButton.frame = CGRect(x: BottomBarLayout.nameX, y: y, width: nameButton.fittingWidth, height: h)
        formatButton.frame = CGRect(x: nameButton.frame.maxX - 2, y: y, width: formatButton.fittingWidth, height: h)
        let sw = sizeLabel.intrinsicContentSize.width + 4
        sizeLabel.frame = CGRect(x: bounds.width - BottomBarLayout.sizeRightInset - sw, y: 7, width: sw, height: 16)
        if let f = nameField { f.frame = nameFieldFrame }
    }

    /// 이름 편집 칸: 이름 자리에서 끌어내기 탭 앞까지.
    private var nameFieldFrame: CGRect {
        let tabLeft = (bounds.width - BottomBarLayout.dragTabSize.width) / 2
        return CGRect(x: BottomBarLayout.nameX + 4, y: 7, width: max(120, tabLeft - BottomBarLayout.nameX - 20), height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.bottomBar.setFill()
        bounds.fill()
        Theme.bottomBarLine.setFill()
        CGRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    @objc func beginRename(_ sender: Any?) {
        guard nameField == nil else { return }
        let f = NSTextField(string: nameButton.text)
        f.font = .systemFont(ofSize: 11)
        f.focusRingType = .exterior
        f.bezelStyle = .squareBezel
        f.target = self
        f.action = #selector(endRename(_:))
        f.frame = nameFieldFrame
        f.setAccessibilityHelp("이름")
        addSubview(f)
        nameField = f
        nameButton.isHidden = true
        formatButton.isHidden = true
        window?.makeFirstResponder(f)
        f.currentEditor()?.selectAll(nil)
        NotificationCenter.default.addObserver(self, selector: #selector(fieldEnded(_:)),
                                               name: NSControl.textDidEndEditingNotification, object: f)
    }

    @objc private func endRename(_ sender: NSTextField) { finishRename() }
    @objc private func fieldEnded(_ note: Notification) { finishRename() }

    func finishRename() {
        guard let f = nameField else { return }
        nameField = nil
        NotificationCenter.default.removeObserver(self, name: NSControl.textDidEndEditingNotification, object: f)
        let s = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        f.removeFromSuperview()
        nameButton.isHidden = false
        formatButton.isHidden = false
        if !s.isEmpty { onRename?(s) }
        needsLayout = true
    }
}

/// 아래 막대의 작은 회색 글자 버튼("88% ▾", "공백", ".png ▾").
final class BarTextButton: DrawnButton {
    var text = "" { didSet { setAccessibilityTitle(text); title = ""; needsDisplay = true; superview?.needsLayout = true } }
    let showsArrow: Bool
    private static let font = NSFont.systemFont(ofSize: 11)

    init(target: AnyObject?, action: Selector?, arrow: Bool) {
        showsArrow = arrow
        super.init(help: "", target: target, action: action)
        toolTip = nil
        drawer = { [weak self] _, r in self?.drawContent(in: r) }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var attributed: NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: Theme.barText])
    }

    var fittingWidth: CGFloat { (attributed.size().width + (showsArrow ? 18 : 14)).rounded() }

    override func accessibilityTitle() -> String? { text }

    private func drawContent(in r: CGRect) {
        let a = attributed
        let s = a.size()
        a.draw(at: CGPoint(x: 5, y: r.midY - s.height / 2))
        if showsArrow {
            IconArt.downTriangle(center: CGPoint(x: 5 + s.width + 5, y: r.midY + 2), width: 4, color: Theme.barText)
        }
    }
}

// MARK: - 끌어내기 탭

/// 아래 막대 가운데에서 솟은 사다리꼴 탭. 창 아래로 13pt 내려오므로 붙은 창(child window)으로 띄운다.
final class DragTabWindow: NSPanel {
    let tabView = DragTabView()

    init() {
        super.init(contentRect: CGRect(origin: .zero, size: BottomBarLayout.dragTabSize),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        contentView = tabView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// 부모 창 아래 막대 가운데에 맞춘다.
    func place(relativeTo parent: NSWindow) {
        let size = BottomBarLayout.dragTabSize
        let topY = parent.frame.minY + WindowLayout.bottomBarHeight - BottomBarLayout.dragTabTopInset
        setFrame(CGRect(x: (parent.frame.midX - size.width / 2).rounded(), y: topY - size.height,
                        width: size.width, height: size.height), display: true)
    }
}

final class DragTabView: NSView, NSDraggingSource {
    var format: ExportFormat = .png { didSet { needsDisplay = true } }
    var fileProvider: (() -> URL?)?
    var onDragged: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = AXHelp.dragOut
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp(AXHelp.dragOut)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static func trapezoid(in b: CGRect) -> NSBezierPath {
        let p = NSBezierPath()
        let inset: CGFloat = 22, r: CGFloat = 8
        p.move(to: CGPoint(x: b.minX, y: b.minY))
        p.line(to: CGPoint(x: b.maxX, y: b.minY))
        p.curve(to: CGPoint(x: b.maxX - inset + r * 0.6, y: b.maxY - r),
                controlPoint1: CGPoint(x: b.maxX - 10, y: b.minY + 2), controlPoint2: CGPoint(x: b.maxX - inset + 6, y: b.maxY - 18))
        p.curve(to: CGPoint(x: b.maxX - inset - r, y: b.maxY), controlPoint1: CGPoint(x: b.maxX - inset, y: b.maxY - 2),
                controlPoint2: CGPoint(x: b.maxX - inset - 3, y: b.maxY))
        p.line(to: CGPoint(x: b.minX + inset + r, y: b.maxY))
        p.curve(to: CGPoint(x: b.minX + inset - r * 0.6, y: b.maxY - r), controlPoint1: CGPoint(x: b.minX + inset + 3, y: b.maxY),
                controlPoint2: CGPoint(x: b.minX + inset, y: b.maxY - 2))
        p.curve(to: CGPoint(x: b.minX, y: b.minY), controlPoint1: CGPoint(x: b.minX + inset - 6, y: b.maxY - 18),
                controlPoint2: CGPoint(x: b.minX + 10, y: b.minY + 2))
        p.close()
        return p
    }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds.insetBy(dx: 1, dy: 0).offsetBy(dx: 0, dy: 0)
        let shape = DragTabView.trapezoid(in: CGRect(x: b.minX, y: b.minY, width: b.width, height: b.height - 3))
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        NSColor(white: 0.85, alpha: 1).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: NSColor(white: 0.97, alpha: 1), ending: NSColor(white: 0.84, alpha: 1))?.draw(in: shape, angle: 90)

        // 가로줄 3개 + 파일 아이콘 + 가로줄 3개
        let midY = bounds.height / 2 - 1
        NSColor(white: 0.62, alpha: 1).setFill()
        for (i, w) in [CGFloat(24), 18, 24].enumerated() {
            let y = midY - 5 + CGFloat(i) * 5
            CGRect(x: bounds.midX - 18 - w, y: y, width: w, height: 1).fill()
            CGRect(x: bounds.midX + 18, y: y, width: w, height: 1).fill()
        }
        let file = CGRect(x: bounds.midX - 9, y: midY - 11, width: 18, height: 22)
        let page = NSBezierPath()
        page.move(to: CGPoint(x: file.minX, y: file.minY))
        page.line(to: CGPoint(x: file.maxX - 5, y: file.minY))
        page.line(to: CGPoint(x: file.maxX, y: file.minY + 5))
        page.line(to: CGPoint(x: file.maxX, y: file.maxY))
        page.line(to: CGPoint(x: file.minX, y: file.maxY))
        page.close()
        NSColor.white.setFill()
        page.fill()
        NSColor(white: 0.6, alpha: 1).setStroke()
        page.lineWidth = 0.8
        page.stroke()
        let badge = CGRect(x: file.minX - 2, y: file.midY - 1, width: file.width + 4, height: 8)
        format.badgeColor.setFill()
        NSBezierPath(roundedRect: badge, xRadius: 1.5, yRadius: 1.5).fill()
        let attr = NSAttributedString(string: format.label, attributes: [
            .font: NSFont.systemFont(ofSize: 6, weight: .heavy), .foregroundColor: NSColor.white])
        let s = attr.size()
        attr.draw(at: CGPoint(x: badge.midX - s.width / 2, y: badge.midY - s.height / 2))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDragged(with event: NSEvent) {
        guard let url = fileProvider?() else { NSSound.beep(); return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let thumb = NSImage(contentsOf: url) ?? NSImage()
        let maxSide: CGFloat = 160
        let scale = min(maxSide / max(thumb.size.width, 1), maxSide / max(thumb.size.height, 1), 1)
        let size = NSSize(width: thumb.size.width * scale, height: thumb.size.height * scale)
        let p = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height),
                              contents: thumb)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation != [] { onDragged?() }
    }
}
