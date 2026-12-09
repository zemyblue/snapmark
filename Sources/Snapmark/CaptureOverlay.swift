import AppKit

/// 영역 캡처 화면에서 고른 것.
enum AreaCaptureResult: Equatable {
    /// 고른 영역(코코아 전역 좌표, 왼쪽 아래 원점).
    case area(CGRect)
    /// 고른 영역을 시간 예약으로.
    case timedArea(CGRect)
    /// 선택 영역이 있는 모니터 전체.
    case fullScreen(CGRect)
    case cancelled
}

/// 영역 캡처 화면(SPEC §3·§7). 모니터마다 투명한 어둡게 하는 창을 띄우고 십자선·선택 영역·손잡이·크기 패널을 그린다.
/// 정지 화면은 찍지 않는다. 결정하면 창을 내리고 호출한 쪽이 `screencapture -R` 로 찍는다.
final class AreaCaptureController: NSObject {
    static private(set) var current: AreaCaptureController?

    private(set) var windows: [CaptureOverlayWindow] = []
    let panel = CapturePanelView()
    private let completion: (AreaCaptureResult) -> Void

    /// 선택 영역(코코아 전역 좌표). 정수 포인트로 둔다.
    var selection: CGRect? {
        didSet {
            windows.forEach { $0.overlay.needsDisplay = true }
            if selection == nil { panel.removeFromSuperview() }
            panel.setSize(selection?.size)
        }
    }
    /// 마우스 위치(전역). 십자선용.
    var mouse: CGPoint? { didSet { windows.forEach { $0.overlay.needsDisplay = true } } }
    /// 마우스로 영역을 끄는 중.
    var isDragging = false
    var aspectLocked = false { didSet { panel.setAspectLocked(aspectLocked) } }

    @discardableResult
    static func begin(completion: @escaping (AreaCaptureResult) -> Void) -> AreaCaptureController? {
        guard current == nil else { return nil }
        let c = AreaCaptureController(completion: completion)
        current = c
        c.show()
        return c
    }

    private init(completion: @escaping (AreaCaptureResult) -> Void) {
        self.completion = completion
        super.init()
        panel.controller = self
    }

    private func show() {
        NSApp.activate(ignoringOtherApps: true)
        let mouseNow = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            let w = CaptureOverlayWindow(screen: screen, controller: self)
            windows.append(w)
            w.orderFrontRegardless()
        }
        mouse = mouseNow
        (windows.first { $0.frame.contains(mouseNow) } ?? windows.first)?.makeKey()
    }

    func finish(_ result: AreaCaptureResult) {
        guard AreaCaptureController.current === self else { return }
        panel.window?.makeFirstResponder(nil)
        windows.forEach { $0.orderOut(nil) }
        // 지금 이벤트를 처리 중인 창일 수 있으므로 다음 차례에 놓아 준다.
        let closing = windows
        windows.removeAll()
        DispatchQueue.main.async { _ = closing }
        AreaCaptureController.current = nil
        completion(result)
    }

    // MARK: 동작

    func cancel() { finish(.cancelled) }

    func captureSelection() {
        guard let s = selection, s.width >= CaptureOverlayLayout.minSelection, s.height >= CaptureOverlayLayout.minSelection else { return }
        finish(.area(s))
    }

    func timedSelection() {
        guard let s = selection else { return }
        finish(.timedArea(s))
    }

    func captureFullScreen() {
        let probe = selection.map { CGPoint(x: $0.midX, y: $0.midY) } ?? mouse ?? .zero
        let screen = NSScreen.screens.first { $0.frame.contains(probe) } ?? NSScreen.screens.first
        finish(.fullScreen(screen?.frame ?? .zero))
    }

    /// 마우스를 뗀 뒤: 고급 옵션을 보이게 했으면 패널, 아니면 바로 캡처.
    func selectionFinished() {
        guard let s = selection else { return }
        if s.width < CaptureOverlayLayout.minSelection || s.height < CaptureOverlayLayout.minSelection {
            selection = nil
            return
        }
        if DefaultsKey.showCaptureOptions.bool { placePanel() } else { captureSelection() }
    }

    /// 패널을 선택 영역 오른쪽 아래에 붙인다.
    func placePanel() {
        guard let s = selection else { return }
        let corner = CGPoint(x: s.maxX, y: s.minY)
        guard let w = windows.first(where: { $0.frame.contains(corner) })
                ?? windows.first(where: { $0.frame.intersects(s) }) ?? windows.first else { return }
        let f = Self.panelFrame(for: s, in: w.frame)
        if panel.superview !== w.overlay { w.overlay.addSubview(panel) }
        panel.frame = CGRect(origin: CGPoint(x: f.minX - w.frame.minX, y: f.minY - w.frame.minY), size: f.size)
        panel.setSize(s.size)
    }

    /// 패널에 숫자를 넣었을 때: 왼쪽 위 모서리는 그대로.
    func setSelectionSize(width: CGFloat?, height: CGFloat?) {
        guard let s = selection else { return }
        var w = max(1, (width ?? s.width).rounded())
        var h = max(1, (height ?? s.height).rounded())
        if aspectLocked, s.width > 0, s.height > 0 {
            if width != nil { h = max(1, (w * s.height / s.width).rounded()) } else if height != nil { w = max(1, (h * s.width / s.height).rounded()) }
        }
        selection = CGRect(x: s.minX, y: s.maxY - h, width: w, height: h)
        placePanel()
    }

    // MARK: 계산(시험에서도 쓴다)

    /// 패널 자리(전역 좌표): 오른쪽 아래 모서리가 선택 영역 오른쪽 아래에서 (45, 27) 벗어난 곳. 화면 밖으로 나가지 않게.
    static func panelFrame(for sel: CGRect, in screen: CGRect) -> CGRect {
        let L = CaptureOverlayLayout.self
        let size = L.panelSize
        var x = sel.maxX + L.panelOffsetFromCorner.width - size.width
        var y = sel.minY - L.panelOffsetFromCorner.height
        let m = L.screenMargin
        x = min(max(x, screen.minX + m), screen.maxX - m - size.width)
        y = min(max(y, screen.minY + m), screen.maxY - m - size.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// 코코아 전역 좌표 → screencapture -R 좌표(주 모니터 왼쪽 위 원점, 정수 포인트).
    static func screencaptureRect(_ r: CGRect, primaryHeight: CGFloat? = nil) -> CGRect {
        let h = primaryHeight ?? NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: r.minX.rounded(), y: (h - r.maxY).rounded(), width: r.width.rounded(), height: r.height.rounded())
    }

    /// 손잡이 중심(전역 좌표). 네 모서리.
    static func handlePoints(_ s: CGRect) -> [CGPoint] {
        [CGPoint(x: s.minX, y: s.minY), CGPoint(x: s.maxX, y: s.minY), CGPoint(x: s.minX, y: s.maxY), CGPoint(x: s.maxX, y: s.maxY)]
    }
}

/// 모니터 하나를 덮는 투명한 창.
final class CaptureOverlayWindow: NSWindow {
    let overlay: CaptureOverlayView

    init(screen: NSScreen, controller: AreaCaptureController) {
        overlay = CaptureOverlayView(controller: controller)
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = overlay
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 어둡게 하기·십자선·선택 영역·손잡이를 그린다. 좌표는 창 안(왼쪽 아래 원점), 계산은 전역 좌표로 한다.
final class CaptureOverlayView: NSView {
    private weak var controllerRef: AreaCaptureController?
    private enum Drag { case new(CGPoint), move(CGRect, CGPoint), resize(anchor: CGPoint) }
    private var drag: Drag?

    init(controller: AreaCaptureController) {
        controllerRef = controller
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var origin: CGPoint { window?.frame.origin ?? .zero }
    private func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -origin.x, dy: -origin.y) }
    private func global(_ event: NSEvent) -> CGPoint {
        let p = event.locationInWindow
        return CGPoint(x: (p.x + origin.x).rounded(), y: (p.y + origin.y).rounded())
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func draw(_ dirtyRect: NSRect) {
        guard let controller = controllerRef else { return }
        NSColor.clear.setFill()
        bounds.fill()
        let dim = NSBezierPath(rect: bounds)
        let sel = controller.selection.map(local)
        if let sel {
            dim.append(NSBezierPath(rect: sel))
            dim.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(CaptureOverlayLayout.dimAlpha).setFill()
        dim.fill()

        if let s = controller.selection {
            let d = CaptureOverlayLayout.handleDiameter
            for c in AreaCaptureController.handlePoints(s) {
                let p = CGPoint(x: c.x - origin.x, y: c.y - origin.y)
                let circle = NSBezierPath(ovalIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d))
                Theme.captureHandleFill.setFill()
                circle.fill()
                Theme.captureHandleRing.setStroke()
                circle.lineWidth = 1
                circle.stroke()
            }
            if controller.isDragging, let sel {
                let text = NSAttributedString(string: "\(Int(s.width)) x \(Int(s.height))", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white])
                let ts = text.size()
                let box = CGRect(x: sel.maxX + 6, y: sel.minY - ts.height - 8, width: ts.width + 10, height: ts.height + 4)
                Theme.capturePanel.setFill()
                NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
                text.draw(at: CGPoint(x: box.minX + 5, y: box.minY + 2))
            }
        } else if let m = controller.mouse, window?.frame.contains(m) == true {
            // 화면 끝까지 가는 가는 흰 십자선
            let p = CGPoint(x: m.x - origin.x + 0.5, y: m.y - origin.y + 0.5)
            let path = NSBezierPath()
            path.move(to: CGPoint(x: bounds.minX, y: p.y)); path.line(to: CGPoint(x: bounds.maxX, y: p.y))
            path.move(to: CGPoint(x: p.x, y: bounds.minY)); path.line(to: CGPoint(x: p.x, y: bounds.maxY))
            path.lineWidth = 1
            Theme.crosshair.setStroke()
            path.stroke()
        }
    }

    // MARK: 마우스

    override func mouseMoved(with event: NSEvent) { controllerRef?.mouse = global(event) }

    override func mouseDown(with event: NSEvent) {
        guard let controller = controllerRef else { return }
        window?.makeKey()
        window?.makeFirstResponder(self)
        let p = global(event)
        controller.mouse = p
        if let s = controller.selection {
            let points = AreaCaptureController.handlePoints(s)
            if let i = points.indices.first(where: { points[$0].distance(to: p) <= CaptureOverlayLayout.handleHit }) {
                drag = .resize(anchor: points[3 - i]) // 맞은편 모서리
                controller.isDragging = true
                return
            }
            if s.contains(p) {
                drag = .move(s, p)
                controller.isDragging = true
                return
            }
        }
        controller.selection = nil
        drag = .new(p)
        controller.isDragging = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let controller = controllerRef else { return }
        let p = global(event)
        controller.mouse = p
        guard let drag else { return }
        switch drag {
        case let .new(start), let .resize(anchor: start):
            controller.selection = CGRect(p1: start, p2: p)
        case let .move(s, start):
            var r = s.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
            if let screen = window?.frame {
                r.origin.x = min(max(r.minX, screen.minX), screen.maxX - r.width)
                r.origin.y = min(max(r.minY, screen.minY), screen.maxY - r.height)
            }
            controller.selection = r
        }
        controller.panel.removeFromSuperview()
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil, let controller = controllerRef else { return }
        drag = nil
        controller.isDragging = false
        needsDisplay = true
        controller.selectionFinished()
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: controllerRef?.cancel() // Esc
        case 36, 76: controllerRef?.captureSelection() // Return, Enter
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { controllerRef?.cancel() }
}

/// 선택 영역 아래의 어두운 둥근 패널: 너비/높이·비율 고정·고급 옵션 표시·[취소][시간 예약][전체 화면][캡처].
final class CapturePanelView: NSView, NSTextFieldDelegate {
    weak var controller: AreaCaptureController?

    let widthField = NSTextField()
    let heightField = NSTextField()
    let widthStepper = NSStepper()
    let heightStepper = NSStepper()
    let linkButton: DrawnButton
    let optionsBox = NSButton(checkboxWithTitle: CaptureOverlayText.showOptions, target: nil, action: nil)
    let cancelButton = NSButton(title: CaptureOverlayText.cancel, target: nil, action: nil)
    let timerButton: DrawnButton
    let fullScreenButton: DrawnButton
    let captureButton = NSButton(title: CaptureOverlayText.capture, target: nil, action: nil)
    private var locked = false

    override init(frame: NSRect) {
        linkButton = DrawnButton(help: CaptureOverlayText.aspectLock, target: nil, action: nil)
        timerButton = DrawnButton(help: CaptureOverlayText.timed, target: nil, action: nil)
        fullScreenButton = DrawnButton(help: CaptureOverlayText.fullScreen, target: nil, action: nil)
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        let L = CaptureOverlayLayout.self

        for (text, cy) in [(CaptureOverlayText.width, L.widthRowCenterY), (CaptureOverlayText.height, L.heightRowCenterY)] {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 12)
            label.textColor = NSColor(white: 0.9, alpha: 1)
            label.alignment = .right
            label.frame = CGRect(x: 0, y: cy - 8, width: L.labelRight, height: 16)
            addSubview(label)
        }
        for (f, st, cy, help) in [(widthField, widthStepper, L.widthRowCenterY, CaptureOverlayText.width),
                                  (heightField, heightStepper, L.heightRowCenterY, CaptureOverlayText.height)] {
            f.frame = CGRect(x: L.fieldX, y: cy - L.fieldSize.height / 2, width: L.fieldSize.width, height: L.fieldSize.height)
            f.bezelStyle = .roundedBezel
            f.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            f.delegate = self
            f.target = self
            f.action = #selector(fieldEntered(_:))
            f.setAccessibilityHelp(help)
            addSubview(f)
            st.frame = CGRect(x: L.stepperX, y: cy - 12, width: 19, height: 24)
            st.minValue = 1
            st.maxValue = 100_000
            st.increment = 1
            st.valueWraps = false
            st.target = self
            st.action = #selector(stepped(_:))
            st.setAccessibilityHelp(help)
            addSubview(st)
        }
        linkButton.frame = CGRect(x: L.linkX, y: L.widthRowCenterY - 4, width: 30, height: L.heightRowCenterY - L.widthRowCenterY + 8)
        linkButton.target = self
        linkButton.action = #selector(linkPressed)
        linkButton.drawer = { [weak self] _, r in self?.drawLink(in: r) }
        addSubview(linkButton)

        optionsBox.frame = CGRect(x: 12, y: L.checkboxY, width: 200, height: 18)
        optionsBox.font = .systemFont(ofSize: 11)
        optionsBox.controlSize = .small
        optionsBox.target = self
        optionsBox.action = #selector(optionsChanged(_:))
        addSubview(optionsBox)

        let row = L.buttonRowCenterY
        func place(_ v: NSView, _ r: CGRect) { v.frame = CGRect(x: r.minX, y: row - r.height / 2, width: r.width, height: r.height) }
        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.keyEquivalent = "\u{1b}"
        place(cancelButton, L.cancelButton)
        captureButton.bezelStyle = .rounded
        captureButton.keyEquivalent = "\r"
        captureButton.target = self
        captureButton.action = #selector(capturePressed)
        place(captureButton, L.captureButton)
        timerButton.target = self
        timerButton.action = #selector(timedPressed)
        timerButton.drawer = { b, r in Self.drawSymbolButton("timer", in: r, pressed: b.isHighlighted) }
        place(timerButton, L.timerButton)
        fullScreenButton.target = self
        fullScreenButton.action = #selector(fullScreenPressed)
        fullScreenButton.drawer = { b, r in Self.drawSymbolButton("viewfinder", in: r, pressed: b.isHighlighted) }
        place(fullScreenButton, L.fullScreenButton)
        for v in [cancelButton, timerButton, fullScreenButton, captureButton] as [NSView] { addSubview(v) }
        setFrameSize(L.panelSize)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        optionsBox.state = DefaultsKey.showCaptureOptions.bool ? .on : .off
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: CaptureOverlayLayout.panelCornerRadius, yRadius: CaptureOverlayLayout.panelCornerRadius)
        Theme.capturePanel.setFill()
        path.fill()
        NSColor(white: 1, alpha: 0.12).setStroke()
        path.stroke()
    }

    // 패널 위 클릭이 오버레이로 새지 않게 한다.
    override func mouseDown(with event: NSEvent) {}

    func setSize(_ size: CGSize?) {
        guard let size else { return }
        for (f, st, v) in [(widthField, widthStepper, size.width), (heightField, heightStepper, size.height)] {
            st.integerValue = Int(v)
            if f.currentEditor() == nil { f.stringValue = "\(Int(v))" }
        }
    }

    func setAspectLocked(_ on: Bool) {
        locked = on
        linkButton.needsDisplay = true
    }

    // MARK: 동작

    func controlTextDidChange(_ obj: Notification) {
        guard let f = obj.object as? NSTextField else { return }
        fieldTyped(f)
    }

    /// 시험에서도 부른다.
    func fieldTyped(_ f: NSTextField) {
        guard let v = Int(f.stringValue.filter(\.isNumber)), v > 0 else { return }
        if f === widthField { controller?.setSelectionSize(width: CGFloat(v), height: nil) } else { controller?.setSelectionSize(width: nil, height: CGFloat(v)) }
    }

    @objc private func fieldEntered(_ sender: NSTextField) {
        fieldTyped(sender)
        controller?.captureSelection()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) { controller?.cancel(); return true }
        return false
    }

    @objc func stepped(_ sender: NSStepper) {
        if sender === widthStepper { controller?.setSelectionSize(width: CGFloat(sender.integerValue), height: nil) } else { controller?.setSelectionSize(width: nil, height: CGFloat(sender.integerValue)) }
    }

    @objc private func linkPressed() { controller?.aspectLocked.toggle() }

    @objc private func optionsChanged(_ sender: NSButton) {
        UserDefaults.standard.set(sender.state == .on, forKey: DefaultsKey.showCaptureOptions.rawValue)
    }

    @objc private func cancelPressed() { controller?.cancel() }
    @objc private func capturePressed() { controller?.captureSelection() }
    @objc private func timedPressed() { controller?.timedSelection() }
    @objc private func fullScreenPressed() { controller?.captureFullScreen() }

    // MARK: 그리기

    /// 비율 고정 고리: 두 칸을 잇는 꺾쇠와 가운데 고리 버튼.
    private func drawLink(in r: CGRect) {
        let line = NSBezierPath()
        line.move(to: CGPoint(x: r.minX + 2, y: r.minY + 2)); line.line(to: CGPoint(x: r.minX + 8, y: r.minY + 2))
        line.line(to: CGPoint(x: r.minX + 8, y: r.maxY - 2)); line.line(to: CGPoint(x: r.minX + 2, y: r.maxY - 2))
        line.lineWidth = 1
        NSColor(white: 0.6, alpha: 1).setStroke()
        line.stroke()
        let box = CGRect(x: r.minX + 4, y: r.midY - 11, width: 22, height: 22)
        let bg = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        (locked ? NSColor.controlAccentColor : NSColor(white: 0.32, alpha: 1)).setFill()
        bg.fill()
        IconArt.symbol("link", in: box.insetBy(dx: 4, dy: 4), color: .white, pointSize: 12)
    }

    private static func drawSymbolButton(_ name: String, in r: CGRect, pressed: Bool) {
        let bg = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        NSColor(white: pressed ? 0.45 : 0.35, alpha: 1).setFill()
        bg.fill()
        IconArt.symbol(name, in: r.insetBy(dx: 6, dy: 5), color: NSColor(srgbRed: 0.45, green: 0.72, blue: 1, alpha: 1), pointSize: 14)
    }
}

// MARK: - 시간 예약 카운트다운

/// 화면 가운데 큰 숫자로 남은 초를 보여 준 뒤 completion 을 부른다.
final class CountdownController {
    static private(set) var current: CountdownController?

    let window: NSWindow
    private let label = NSTextField(labelWithString: "")
    private var remaining: Int
    private var timer: Timer?
    private let completion: () -> Void

    @discardableResult
    static func start(seconds: Int, completion: @escaping () -> Void) -> CountdownController? {
        guard current == nil else { return nil }
        let c = CountdownController(seconds: max(1, seconds), completion: completion)
        current = c
        c.run()
        return c
    }

    var remainingSeconds: Int { remaining }
    var text: String { label.stringValue }

    private init(seconds: Int, completion: @escaping () -> Void) {
        remaining = seconds
        self.completion = completion
        let side = CaptureOverlayLayout.countdownSize
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens[0]
        let frame = CGRect(x: screen.frame.midX - side / 2, y: screen.frame.midY - side / 2, width: side, height: side)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .screenSaver
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let bg = NSView(frame: CGRect(origin: .zero, size: frame.size))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = Theme.countdownBackground.cgColor
        bg.layer?.cornerRadius = 28
        label.font = .monospacedDigitSystemFont(ofSize: CaptureOverlayLayout.countdownFontSize, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        let h = label.font!.boundingRectForFont.height
        label.frame = CGRect(x: 0, y: (side - h) / 2 + 8, width: side, height: h)
        bg.addSubview(label)
        window.contentView = bg
    }

    private func run() {
        label.stringValue = "\(remaining)"
        window.orderFrontRegardless()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        remaining -= 1
        if remaining > 0 {
            label.stringValue = "\(remaining)"
            return
        }
        timer?.invalidate()
        timer = nil
        window.orderOut(nil)
        CountdownController.current = nil
        // 창이 화면에서 사라진 뒤에 찍는다.
        Timer.scheduledTimer(withTimeInterval: CaptureOverlayLayout.grabDelay, repeats: false) { [completion] _ in completion() }
    }
}
