import AppKit

/// 도구 열이 편집 창에 알리는 일.
protocol ToolColumnDelegate: AnyObject {
    func toolColumn(_ column: ToolColumnView, didSelect tool: ToolKind)
    func toolColumn(_ column: ToolColumnView, didSelectStamp kind: StampKind)
    func toolColumn(_ column: ToolColumnView, didSelectColor color: NSColor)
    func toolColumnDidRequestCustomColor(_ column: ToolColumnView)
    func toolColumn(_ column: ToolColumnView, didSelectSize index: Int)
}

/// 왼쪽 도구 열(폭 57). 안쪽 띠에 도구 열과 하위 열이 나란히 있고, 하위 열을 열면 띠가 왼쪽으로 밀린다.
final class ToolColumnView: NSView {
    weak var delegate: ToolColumnDelegate?

    private(set) var tool: ToolKind = .arrow
    private(set) var color: NSColor = Palette.colors[Palette.defaultColorIndex]
    private(set) var sizeIndex = Palette.defaultSizeIndex
    private(set) var stampKind: StampKind = StampKind.defaultKind
    private(set) var openSub: SubColumnKind?
    private(set) var pinned = false
    /// 묶음마다 마지막으로 고른 도구.
    private var lastTool: [ToolGroup: ToolKind] = [:]

    private let strip = FlippedView()
    private(set) var groupButtons: [ToolGroup: DrawnButton] = [:]
    private(set) var colorButton: DrawnButton!
    private(set) var sizeButton: DrawnButton!
    private let separator = SeparatorImageView()
    private(set) var pinButton: DrawnButton!
    private(set) var subButtons: [DrawnButton] = []
    /// 하위 열 항목(버튼 순서와 같다).
    private var subEntries: [SubEntry] = []

    enum SubEntry {
        case item(SubItem)
        case color(Int)
        case customColor
        case size(Int)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(strip)
        for g in ToolGroup.allCases {
            let b = DrawnButton(help: g.help, target: self, action: #selector(groupPressed(_:)))
            b.tag = g.rawValue
            b.drawer = { [weak self] _, r in self?.drawGroupButton(g, in: r) }
            groupButtons[g] = b
            strip.addSubview(b)
        }
        strip.addSubview(separator)
        colorButton = DrawnButton(help: AXHelp.color, target: self, action: #selector(colorPressed(_:)))
        colorButton.drawer = { [weak self] _, r in
            guard let self else { return }
            IconArt.colorWell(self.color, in: r)
            IconArt.cornerTriangle(in: r, color: .white)
        }
        sizeButton = DrawnButton(help: AXHelp.size, target: self, action: #selector(sizePressed(_:)))
        sizeButton.drawer = { [weak self] _, r in
            guard let self else { return }
            IconArt.sizeWell(index: self.sizeIndex, in: r)
            IconArt.cornerTriangle(in: r, color: .white)
        }
        strip.addSubview(colorButton)
        strip.addSubview(sizeButton)
        pinButton = DrawnButton(help: AXHelp.pin, target: self, action: #selector(pinPressed(_:)))
        pinButton.setButtonType(.toggle)
        pinButton.drawer = { [weak self] b, r in
            guard let self else { return }
            if self.pinned { Self.drawSelectedBackground(in: r, crop: false) }
            IconArt.pin(in: r, color: self.pinned ? .white : Theme.icon, pinned: self.pinned)
        }
        pinButton.isHidden = true
        strip.addSubview(pinButton)
        for g in ToolGroup.allCases { lastTool[g] = g.defaultTool }
        updateState()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // MARK: 배치

    /// 창 높이 전체를 기준으로 세로 가운데(Skitch 와 같다). 이 뷰의 윗변이 창 위에서 얼마나 내려와 있는지 받는다.
    var windowHeight: CGFloat = WindowLayout.defaultSize.height { didSet { needsLayout = true } }

    private var stackTop: CGFloat {
        max(ColumnLayout.minTopMargin, ((windowHeight - ColumnLayout.stackHeight) / 2 - WindowLayout.topChrome).rounded())
    }

    private func rowY(_ row: Int) -> CGFloat { stackTop + CGFloat(row) * ColumnLayout.pitch }

    override func layout() {
        super.layout()
        let size = ColumnLayout.buttonSize
        strip.frame = CGRect(x: openSub == nil ? 0 : -ColumnLayout.slideDistance, y: 0,
                             width: ColumnLayout.subColumnX + size + 20, height: bounds.height)
        for g in ToolGroup.allCases {
            groupButtons[g]?.frame = CGRect(x: ColumnLayout.buttonX, y: rowY(g.row), width: size, height: size)
        }
        separator.frame = CGRect(x: ColumnLayout.buttonX, y: stackTop + ColumnLayout.separatorY,
                                 width: size, height: ColumnLayout.separatorHeight)
        colorButton.frame = CGRect(x: ColumnLayout.buttonX, y: stackTop + ColumnLayout.colorY, width: size, height: size)
        sizeButton.frame = CGRect(x: ColumnLayout.buttonX, y: stackTop + ColumnLayout.sizeY, width: size, height: size)
        pinButton.frame = CGRect(x: ColumnLayout.subColumnX, y: rowY(0), width: size, height: size)
        if let kind = openSub {
            for (i, b) in subButtons.enumerated() {
                b.frame = CGRect(x: ColumnLayout.subColumnX, y: rowY(kind.firstRow + i), width: size, height: size)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.column.setFill()
        bounds.fill()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 오른쪽 세로선은 띠 위에 그린다.
        if lineView.superview == nil { addSubview(lineView) }
    }

    private lazy var lineView: NSView = {
        let v = ColoredView(color: Theme.columnLine)
        v.autoresizingMask = [.minXMargin, .height]
        v.frame = CGRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height)
        return v
    }()

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        lineView.frame = CGRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height)
    }

    // MARK: 상태

    /// 편집 창이 도구를 바꿨을 때(메뉴·단축키) 부른다.
    func setTool(_ t: ToolKind) {
        tool = t
        if t != .select { lastTool[t.group] = t }
        updateState()
    }

    func setColor(_ c: NSColor) { color = c; updateState() }
    func setSize(_ i: Int) { sizeIndex = i; updateState() }
    func setStamp(_ k: StampKind) { stampKind = k; updateState() }

    /// 묶음 버튼에 보일 도구.
    func displayedTool(for g: ToolGroup) -> ToolKind { tool.group == g && tool != .select ? tool : (lastTool[g] ?? g.defaultTool) }

    private func updateState() {
        let dim = !tool.usesColor
        colorButton.alphaValue = dim ? ColumnLayout.dimmedAlpha : 1
        sizeButton.alphaValue = dim ? ColumnLayout.dimmedAlpha : 1
        for b in groupButtons.values { b.needsDisplay = true }
        colorButton.needsDisplay = true
        sizeButton.needsDisplay = true
        pinButton.state = pinned ? .on : .off
        pinButton.needsDisplay = true
        subButtons.forEach { $0.needsDisplay = true }
    }

    // MARK: 그리기

    static func drawSelectedBackground(in r: CGRect, crop: Bool) {
        (crop ? Theme.selectedCropButton : Theme.selectedButton).setFill()
        NSBezierPath(roundedRect: r, xRadius: ColumnLayout.cornerRadius, yRadius: ColumnLayout.cornerRadius).fill()
    }

    private func drawGroupButton(_ g: ToolGroup, in r: CGRect) {
        let selected = tool.group == g && tool != .select
        if selected { Self.drawSelectedBackground(in: r, crop: g.darkSelection) }
        IconArt.tool(displayedTool(for: g), in: r, color: selected ? Theme.iconSelected : Theme.icon, stamp: stampKind)
        if g.isGrouped { IconArt.cornerTriangle(in: r, color: selected ? .white : Theme.icon) }
    }

    private func drawSubEntry(_ e: SubEntry, in r: CGRect) {
        switch e {
        case let .item(.tool(t)):
            let selected = tool == t
            if selected { Self.drawSelectedBackground(in: r, crop: false) }
            IconArt.tool(t, in: r, color: selected ? .white : Theme.icon, stamp: stampKind)
        case let .item(.stamp(k)):
            if tool == .stamp && stampKind == k { Self.drawSelectedBackground(in: r, crop: false) }
            StampArt.drawTagIcon(k, in: r, tint: k.color, fg: Theme.icon)
        case let .color(i):
            let c = Palette.colors[i]
            // Skitch 처럼 색 하위 열은 고른 색에 배경을 깔지 않는다(주 열의 색 버튼이 현재 색을 보여 준다).
            IconArt.colorWell(c, in: r, ringColor: i == 6 ? NSColor(white: 0.35, alpha: 1) : NSColor(white: 0.93, alpha: 1))
        case .customColor:
            IconArt.customColorWell(in: r)
        case let .size(i):
            if i == sizeIndex {
                IconArt.colorWell(NSColor(white: 0.97, alpha: 1), in: r)
                IconArt.slash(index: i, center: CGPoint(x: r.midX, y: r.midY), color: NSColor(white: 0.33, alpha: 1), length: 6)
            } else {
                IconArt.slash(index: i, center: CGPoint(x: r.midX, y: r.midY), color: Theme.icon, length: 5)
            }
        }
    }

    // MARK: 동작

    @objc private func groupPressed(_ sender: NSButton) {
        guard let g = ToolGroup(rawValue: sender.tag) else { return }
        if g.isGrouped, tool.group == g, tool != .select {
            toggleSub(.group(g))
            return
        }
        closeSub(animated: true)
        let t = lastTool[g] ?? g.defaultTool
        setTool(t)
        delegate?.toolColumn(self, didSelect: t)
    }

    @objc private func colorPressed(_ sender: NSButton) { toggleSub(.color) }
    @objc private func sizePressed(_ sender: NSButton) { toggleSub(.size) }

    @objc private func pinPressed(_ sender: NSButton) {
        pinned.toggle()
        updateState()
    }

    @objc private func subPressed(_ sender: NSButton) {
        guard sender.tag < subEntries.count else { return }
        switch subEntries[sender.tag] {
        case let .item(.tool(t)):
            setTool(t)
            delegate?.toolColumn(self, didSelect: t)
        case let .item(.stamp(k)):
            stampKind = k
            setTool(.stamp)
            delegate?.toolColumn(self, didSelectStamp: k)
            delegate?.toolColumn(self, didSelect: .stamp)
        case let .color(i):
            setColor(Palette.colors[i])
            delegate?.toolColumn(self, didSelectColor: Palette.colors[i])
        case .customColor:
            delegate?.toolColumnDidRequestCustomColor(self)
        case let .size(i):
            setSize(i)
            delegate?.toolColumn(self, didSelectSize: i)
        }
        if !pinned { closeSub(animated: true) }
    }

    private func toggleSub(_ kind: SubColumnKind) {
        if openSub == kind { closeSub(animated: true) } else { openSubColumn(kind) }
    }

    func openSubColumn(_ kind: SubColumnKind) {
        subButtons.forEach { $0.removeFromSuperview() }
        subEntries = entries(for: kind)
        subButtons = subEntries.enumerated().map { i, e in
            let b = DrawnButton(help: help(for: e), target: self, action: #selector(subPressed(_:)))
            b.tag = i
            b.drawer = { [weak self] _, r in self?.drawSubEntry(e, in: r) }
            strip.addSubview(b)
            return b
        }
        pinButton.isHidden = false
        let wasOpen = openSub != nil
        openSub = kind
        layoutSubtreeIfNeeded()
        needsLayout = true
        layout()
        if !wasOpen { slide(to: -ColumnLayout.slideDistance) }
        updateState()
    }

    /// 하위 열 바깥을 눌렀을 때: 압정이 꺼져 있으면 아무것도 바꾸지 않고 닫는다. 닫았으면 true.
    @discardableResult
    func closeSubForOutsideClick() -> Bool {
        guard openSub != nil, !pinned else { return false }
        closeSub(animated: true)
        return true
    }

    /// 하위 열 빈 곳(단추 아닌 곳)을 눌러도 닫는다.
    override func mouseDown(with event: NSEvent) {
        if !closeSubForOutsideClick() { super.mouseDown(with: event) }
    }

    func closeSub(animated: Bool) {
        guard openSub != nil else { return }
        openSub = nil
        if animated {
            slide(to: 0) { [weak self] in self?.removeSubButtons() }
        } else {
            strip.frame.origin.x = 0
            removeSubButtons()
        }
    }

    private func removeSubButtons() {
        guard openSub == nil else { return }
        subButtons.forEach { $0.removeFromSuperview() }
        subButtons = []
        subEntries = []
        pinButton.isHidden = true
    }

    private func slide(to x: CGFloat, completion: (() -> Void)? = nil) {
        strip.frame.origin.x = openSub == nil ? -ColumnLayout.slideDistance : 0
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = ColumnLayout.slideDuration
            strip.animator().frame.origin.x = x
        }, completionHandler: completion)
    }

    private func entries(for kind: SubColumnKind) -> [SubEntry] {
        switch kind {
        case let .group(g): return g.subItems.map { .item($0) }
        case .color: return Palette.colors.indices.map { .color($0) } + [.customColor]
        case .size: return Palette.strokeWidths.indices.map { .size($0) }
        }
    }

    private func help(for e: SubEntry) -> String {
        switch e {
        case let .item(item): return item.help
        case let .color(i): return Palette.colorNames[i]
        case .customColor: return Palette.customColorName
        case let .size(i): return Palette.sizeLabels[i]
        }
    }

    /// 시험용: 하위 열 항목 버튼을 찾는다.
    func subButton(matching help: String) -> DrawnButton? { subButtons.first { $0.toolTip == help } }
}

/// 구분선 그림(폭 40, 두께 2 흰 선).
final class SeparatorImageView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let w = ColumnLayout.separatorLineWidth, t = ColumnLayout.separatorLineThickness
        NSColor(white: 0.95, alpha: 1).setFill()
        CGRect(x: (bounds.width - w) / 2, y: (bounds.height - t) / 2, width: w, height: t).fill()
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
}

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class ColoredView: NSView {
    var color: NSColor { didSet { needsDisplay = true } }
    init(color: NSColor) { self.color = color; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { color.setFill(); bounds.fill() }
}
