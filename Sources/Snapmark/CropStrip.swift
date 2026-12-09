import AppKit

/// 자르기 도구를 고르면 캔버스 위쪽에 뜨는 띠(06-crop-mode.png).
/// 왼쪽: 자르기 아이콘·토글·크기 조정 아이콘, 가운데: [너비] x [높이], 오른쪽: [✕ 취소] [✓ 적용].
final class CropStripView: NSView, NSTextFieldDelegate {
    enum Field: Int { case width, height }

    let cropIconButton: DrawnButton
    let toggleButton: DrawnButton
    let resizeIconButton: DrawnButton
    let widthField = CropSizeField()
    let heightField = CropSizeField()
    let timesLabel = NSTextField(labelWithString: "x")
    let cancelButton: DrawnButton
    let applyButton: DrawnButton

    private(set) var mode: CropMode = .crop

    var onModeChange: ((CropMode) -> Void)?
    var onSizeTyped: ((Field, Int) -> Void)?
    var onApply: (() -> Void)?
    var onCancel: (() -> Void)?

    override init(frame: NSRect) {
        cropIconButton = DrawnButton(help: AXHelp.cropMode, target: nil, action: nil)
        toggleButton = DrawnButton(help: AXHelp.cropToggle, target: nil, action: nil)
        resizeIconButton = DrawnButton(help: AXHelp.resizeMode, target: nil, action: nil)
        cancelButton = DrawnButton(help: AXHelp.cancel, target: nil, action: nil)
        applyButton = DrawnButton(help: AXHelp.apply, target: nil, action: nil)
        super.init(frame: frame)
        for (b, sel) in [(cropIconButton, #selector(cropIconPressed)), (toggleButton, #selector(togglePressed)),
                         (resizeIconButton, #selector(resizeIconPressed)), (cancelButton, #selector(cancelPressed)),
                         (applyButton, #selector(applyPressed))] {
            b.target = self
            b.action = sel
            addSubview(b)
        }
        cropIconButton.drawer = { [weak self] _, r in
            IconArt.tool(.crop, in: r, color: self?.mode == .crop ? Theme.cropStripIconActive : Theme.cropStripIcon, stamp: .question)
        }
        resizeIconButton.drawer = { [weak self] _, r in
            Self.drawResizeIcon(in: r, color: self?.mode == .resize ? Theme.cropStripIconActive : Theme.cropStripIcon)
        }
        toggleButton.drawer = { [weak self] _, r in Self.drawToggle(in: r, on: self?.mode == .resize) }
        cancelButton.drawer = { b, r in Self.drawButton(in: r, title: AXHelp.cancel, glyph: .cross, pressed: b.isHighlighted) }
        applyButton.drawer = { b, r in Self.drawButton(in: r, title: AXHelp.apply, glyph: .check, pressed: b.isHighlighted) }
        cancelButton.setAccessibilityTitle(AXHelp.cancel)
        applyButton.setAccessibilityTitle(AXHelp.apply)

        for (f, kind) in [(widthField, Field.width), (heightField, Field.height)] {
            f.tag = kind.rawValue
            f.delegate = self
            f.target = self
            f.action = #selector(fieldEntered(_:))
            f.setAccessibilityHelp(kind == .width ? AXHelp.cropWidth : AXHelp.cropHeight)
            addSubview(f)
        }
        timesLabel.textColor = Theme.cropStripIcon
        timesLabel.font = .systemFont(ofSize: 12)
        timesLabel.alignment = .center
        addSubview(timesLabel)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.canvas.setFill()
        bounds.fill()
    }

    override func layout() {
        super.layout()
        let L = CropStripLayout.self
        let cy = L.height / 2
        func centered(_ cx: CGFloat, _ size: CGSize) -> CGRect {
            CGRect(x: (cx - size.width / 2).rounded(), y: (cy - size.height / 2).rounded(), width: size.width, height: size.height)
        }
        let icon = CGSize(width: L.iconSize, height: L.iconSize)
        cropIconButton.frame = centered(L.cropIconCenterX, icon)
        toggleButton.frame = centered(L.toggleCenterX, CGSize(width: L.toggleSize.width + 6, height: L.iconSize))
        resizeIconButton.frame = centered(L.resizeIconCenterX, icon)

        let pairWidth = L.fieldSize.width * 2 + L.fieldGap
        let fx = (bounds.width / 2 - pairWidth / 2).rounded()
        widthField.frame = CGRect(origin: CGPoint(x: fx, y: L.fieldY), size: L.fieldSize)
        heightField.frame = CGRect(origin: CGPoint(x: fx + L.fieldSize.width + L.fieldGap, y: L.fieldY), size: L.fieldSize)
        timesLabel.frame = CGRect(x: widthField.frame.maxX, y: L.fieldY, width: L.fieldGap, height: L.fieldSize.height)

        let bw = L.buttonSize.width
        applyButton.frame = CGRect(x: bounds.width - L.rightInset - bw, y: L.buttonY, width: bw, height: L.buttonSize.height)
        cancelButton.frame = CGRect(x: applyButton.frame.minX - L.buttonGap - bw, y: L.buttonY, width: bw, height: L.buttonSize.height)
    }

    // MARK: 상태

    func setMode(_ m: CropMode) {
        mode = m
        [cropIconButton, toggleButton, resizeIconButton].forEach { $0.needsDisplay = true }
    }

    /// 칸에 보일 크기(픽셀). 입력 중인 칸은 건드리지 않는다.
    func setSize(_ size: CGSize) {
        for (f, v) in [(widthField, size.width), (heightField, size.height)] {
            let text = "\(Int(v.rounded()))"
            if f.currentEditor() != nil { continue }
            if f.stringValue != text { f.stringValue = text }
        }
    }

    /// 입력 중인 칸이 있으면 내려놓는다.
    func endEditing() {
        if let w = window, [widthField, heightField].contains(where: { $0.currentEditor() != nil }) {
            w.makeFirstResponder(nil)
        }
    }

    // MARK: 동작

    @objc private func cropIconPressed() { changeMode(.crop) }
    @objc private func resizeIconPressed() { changeMode(.resize) }
    @objc private func togglePressed() { changeMode(mode == .crop ? .resize : .crop) }

    private func changeMode(_ m: CropMode) {
        guard m != mode else { return }
        endEditing()
        setMode(m)
        onModeChange?(m)
    }

    @objc private func cancelPressed() { endEditing(); onCancel?() }
    @objc private func applyPressed() { endEditing(); onApply?() }

    /// 칸에서 Enter = 적용.
    @objc private func fieldEntered(_ sender: NSTextField) {
        typed(sender)
        onApply?()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let f = obj.object as? NSTextField else { return }
        typed(f)
    }

    /// 시험에서 칸에 쓴 값을 반영할 때도 부른다.
    func typed(_ f: NSTextField) {
        guard let kind = Field(rawValue: f.tag) else { return }
        let digits = f.stringValue.filter(\.isNumber)
        guard let v = Int(digits), v > 0 else { return }
        onSizeTyped?(kind, v)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            endEditing()
            onCancel?()
            return true
        }
        return false
    }

    // MARK: 그리기

    private enum Glyph { case cross, check }

    private static func drawButton(in r: CGRect, title: String, glyph: Glyph, pressed: Bool) {
        let box = r.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
        let g = NSGradient(starting: pressed ? Theme.cropButtonBottom : Theme.cropButtonTop,
                           ending: pressed ? Theme.cropButtonTop : Theme.cropButtonBottom)
        g?.draw(in: path, angle: 90)
        Theme.cropButtonBorder.setStroke()
        path.lineWidth = 1
        path.stroke()

        let font = NSFont.systemFont(ofSize: 13)
        let text = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: Theme.cropButtonText])
        let ts = text.size()
        let glyphSize: CGFloat = 10, gap: CGFloat = 12
        let total = glyphSize + gap + ts.width
        let x0 = (r.midX - total / 2).rounded()
        let gc = CGPoint(x: x0 + glyphSize / 2, y: r.midY)
        let p = NSBezierPath()
        switch glyph {
        case .cross:
            p.move(to: CGPoint(x: gc.x - 5, y: gc.y - 5)); p.line(to: CGPoint(x: gc.x + 5, y: gc.y + 5))
            p.move(to: CGPoint(x: gc.x + 5, y: gc.y - 5)); p.line(to: CGPoint(x: gc.x - 5, y: gc.y + 5))
        case .check:
            p.move(to: CGPoint(x: gc.x - 5, y: gc.y)); p.line(to: CGPoint(x: gc.x - 1.5, y: gc.y + 4.5))
            p.line(to: CGPoint(x: gc.x + 5.5, y: gc.y - 5))
        }
        p.lineWidth = 2.2
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        Theme.cropButtonText.setStroke()
        p.stroke()
        text.draw(at: CGPoint(x: x0 + glyphSize + gap, y: (r.midY - ts.height / 2).rounded()))
    }

    private static func drawToggle(in r: CGRect, on: Bool) {
        let s = CropStripLayout.toggleSize
        let track = CGRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2 + 2, width: s.width, height: s.height - 4)
        Theme.cropStripIcon.setFill()
        NSBezierPath(roundedRect: track, xRadius: track.height / 2, yRadius: track.height / 2).fill()
        let d = s.height
        let knob = CGRect(x: on ? track.maxX - d : track.minX, y: r.midY - d / 2, width: d, height: d)
        NSColor(white: 0.78, alpha: 1).setFill()
        NSBezierPath(ovalIn: knob).fill()
    }

    /// 크기 조정 아이콘: 사각형 안에 대각선 양방향 화살표.
    private static func drawResizeIcon(in r: CGRect, color: NSColor) {
        let b = CGRect(x: r.midX - 9, y: r.midY - 9, width: 18, height: 18)
        color.setStroke()
        color.setFill()
        let frame = NSBezierPath(rect: b.insetBy(dx: 1, dy: 1))
        frame.lineWidth = 2
        frame.stroke()
        let p = NSBezierPath()
        p.move(to: CGPoint(x: b.minX + 4, y: b.maxY - 4))
        p.line(to: CGPoint(x: b.maxX - 4, y: b.minY + 4))
        p.lineWidth = 2
        p.stroke()
        for (tip, dir) in [(CGPoint(x: b.maxX - 3, y: b.minY + 3), CGFloat(1)), (CGPoint(x: b.minX + 3, y: b.maxY - 3), CGFloat(-1))] {
            let head = NSBezierPath()
            head.move(to: tip)
            head.line(to: CGPoint(x: tip.x - 6 * dir, y: tip.y))
            head.line(to: CGPoint(x: tip.x, y: tip.y + 6 * dir))
            head.close()
            head.fill()
        }
    }
}

/// 흰 테두리 어두운 숫자 칸.
final class CropSizeField: NSTextField {
    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        drawsBackground = true
        backgroundColor = Theme.canvas
        textColor = Theme.cropFieldText
        font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        alignment = .center
        focusRingType = .none
        wantsLayer = true
        layer?.borderColor = Theme.cropFieldBorder.cgColor
        layer?.borderWidth = 1
        cell?.usesSingleLineMode = true
        cell?.isScrollable = true
    }

    required init?(coder: NSCoder) { fatalError() }
}
