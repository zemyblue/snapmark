import AppKit

/// 스탬프 그림. 캔버스 주석과 도구 열 아이콘이 함께 쓴다(뒤집힌 좌표계 기준).
enum StampArt {
    /// 흰 원 + 두꺼운 색 테두리 + 가운데 색 글리프. tip 이 있으면 그쪽으로 뾰족한 꼬리를 붙인다.
    static func draw(_ kind: StampKind, center c: CGPoint, radius r: CGFloat, tip: CGPoint?, shadowScale: CGFloat) {
        let color = kind.color
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.4)
        shadow.shadowBlurRadius = max(r * 0.1, 2 * shadowScale)
        shadow.shadowOffset = NSSize(width: 0, height: -max(r * 0.06, 1.5 * shadowScale))
        shadow.set()
        if let tip, let tail = tailPath(center: c, radius: r, tip: tip) {
            NSColor.white.setStroke()
            tail.lineWidth = r * 0.14
            tail.stroke()
            color.setFill()
            tail.fill()
        }
        NSColor.white.setFill()
        NSBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)).fill()
        NSGraphicsContext.restoreGraphicsState()
        if let tip, let tail = tailPath(center: c, radius: r, tip: tip) {
            color.setFill()
            tail.fill()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: CGRect(x: c.x - r * 0.97, y: c.y - r * 0.97, width: r * 1.94, height: r * 1.94)).fill()
        }
        NSColor(white: 0.82, alpha: 1).setStroke()
        let edge = NSBezierPath(ovalIn: CGRect(x: c.x - r * 0.975, y: c.y - r * 0.975, width: r * 1.95, height: r * 1.95))
        edge.lineWidth = r * 0.05
        edge.stroke()
        let ring = NSBezierPath(ovalIn: CGRect(x: c.x - r * 0.78, y: c.y - r * 0.78, width: r * 1.56, height: r * 1.56))
        ring.lineWidth = r * 0.2
        color.setStroke()
        ring.stroke()
        drawGlyph(kind, center: c, radius: r * 0.62, color: color)
    }

    /// 원 가장자리에서 tip 까지 뾰족한 꼬리. 너무 가까우면 nil.
    static func tailPath(center c: CGPoint, radius r: CGFloat, tip: CGPoint) -> NSBezierPath? {
        let dx = tip.x - c.x, dy = tip.y - c.y
        let len = (dx * dx + dy * dy).squareRoot()
        guard len > r * 1.1 else { return nil }
        let a = atan2(dy, dx), spread: CGFloat = 0.62
        let p1 = CGPoint(x: c.x + cos(a + spread) * r * 0.9, y: c.y + sin(a + spread) * r * 0.9)
        let p2 = CGPoint(x: c.x + cos(a - spread) * r * 0.9, y: c.y + sin(a - spread) * r * 0.9)
        let path = NSBezierPath()
        path.move(to: p1)
        path.line(to: tip)
        path.line(to: p2)
        path.close()
        path.lineJoinStyle = .round
        return path
    }

    /// 글리프를 선으로 그린다(글꼴에 따라 그림 문자로 바뀌지 않게).
    static func drawGlyph(_ kind: StampKind, center c: CGPoint, radius g: CGFloat, color: NSColor) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: c.x + x * g, y: c.y + y * g) }
        color.setStroke()
        color.setFill()
        switch kind {
        case .approved:
            let path = NSBezierPath()
            path.move(to: p(-0.55, 0.02)); path.line(to: p(-0.15, 0.42)); path.line(to: p(0.58, -0.42))
            path.lineWidth = g * 0.34; path.lineCapStyle = .round; path.lineJoinStyle = .round
            path.stroke()
        case .rejected:
            let path = NSBezierPath()
            path.move(to: p(-0.42, -0.42)); path.line(to: p(0.42, 0.42))
            path.move(to: p(0.42, -0.42)); path.line(to: p(-0.42, 0.42))
            path.lineWidth = g * 0.34; path.lineCapStyle = .round
            path.stroke()
        case .perfect:
            let path = NSBezierPath()
            path.move(to: p(0, 0.62))
            path.curve(to: p(-0.68, -0.12), controlPoint1: p(-0.35, 0.35), controlPoint2: p(-0.68, 0.18))
            path.curve(to: p(0, -0.38), controlPoint1: p(-0.68, -0.62), controlPoint2: p(-0.12, -0.62))
            path.curve(to: p(0.68, -0.12), controlPoint1: p(0.12, -0.62), controlPoint2: p(0.68, -0.62))
            path.curve(to: p(0, 0.62), controlPoint1: p(0.68, 0.18), controlPoint2: p(0.35, 0.35))
            path.close()
            path.fill()
        case .question, .attention:
            let font = NSFont.systemFont(ofSize: g * 1.75, weight: .black)
            let attr = NSAttributedString(string: kind.glyph, attributes: [.font: font, .foregroundColor: color])
            let s = attr.size()
            attr.draw(at: CGPoint(x: c.x - s.width / 2, y: c.y - s.height / 2))
        }
    }

    /// 도구 열 아이콘: 왼쪽에 꼬리가 달린 태그 모양.
    static func drawTagIcon(_ kind: StampKind, in r: CGRect, tint: NSColor?, fg: NSColor) {
        let c = CGPoint(x: r.midX + 3, y: r.midY)
        let rad: CGFloat = 10
        let tail = NSBezierPath()
        tail.move(to: CGPoint(x: c.x - 2, y: c.y - 6.5))
        tail.line(to: CGPoint(x: c.x - 14, y: c.y - 6.5))
        tail.line(to: CGPoint(x: c.x - 19, y: c.y))
        tail.line(to: CGPoint(x: c.x - 14, y: c.y + 6.5))
        tail.line(to: CGPoint(x: c.x - 2, y: c.y + 6.5))
        tail.close()
        tail.lineJoinStyle = .round
        (tint ?? fg).setFill()
        tail.fill()
        let outer = NSBezierPath(ovalIn: CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2))
        NSColor.white.setFill()
        outer.fill()
        let ring = NSBezierPath(ovalIn: CGRect(x: c.x - rad + 2.2, y: c.y - rad + 2.2, width: rad * 2 - 4.4, height: rad * 2 - 4.4))
        ring.lineWidth = 2.4
        (tint ?? Theme.column).setStroke()
        ring.stroke()
        drawGlyph(kind, center: c, radius: 4.6, color: tint ?? Theme.column)
    }
}

/// 도구 열·위 막대 아이콘을 코드로 그린다. 모두 뒤집힌(위가 0) 좌표계, 42×42 칸 기준.
enum IconArt {
    static func tool(_ t: ToolKind, in r: CGRect, color fg: NSColor, stamp: StampKind) {
        let cx = r.midX, cy = r.midY
        fg.setStroke(); fg.setFill()
        switch t {
        case .select, .arrow:
            Arrow.path(from: CGPoint(x: cx + 10, y: cy - 10), to: CGPoint(x: cx - 10, y: cy + 10), width: 3.4).fill()
        case .text:
            let attr = NSAttributedString(string: "a", attributes: [
                .font: NSFont.systemFont(ofSize: 31, weight: .heavy), .foregroundColor: fg])
            let s = attr.size()
            attr.draw(at: CGPoint(x: cx - s.width / 2, y: cy - s.height / 2 - 3))
        case .rectangle:
            let p = NSBezierPath(rect: CGRect(x: cx - 9, y: cy - 7.5, width: 18, height: 15))
            p.lineWidth = 3.2; p.stroke()
        case .roundedRectangle:
            let p = NSBezierPath(roundedRect: CGRect(x: cx - 9, y: cy - 7.5, width: 18, height: 15), xRadius: 5, yRadius: 5)
            p.lineWidth = 3.2; p.stroke()
        case .ellipse:
            let p = NSBezierPath(ovalIn: CGRect(x: cx - 9.5, y: cy - 7, width: 19, height: 14))
            p.lineWidth = 3.2; p.stroke()
        case .line:
            let p = NSBezierPath()
            p.move(to: CGPoint(x: cx - 8.5, y: cy + 8.5)); p.line(to: CGPoint(x: cx + 8.5, y: cy - 8.5))
            p.lineWidth = 3.4; p.lineCapStyle = .round; p.stroke()
        case .marker:
            pen(cx: cx, cy: cy, chisel: false)
        case .highlighter:
            pen(cx: cx, cy: cy, chisel: true)
        case .stamp:
            StampArt.drawTagIcon(stamp, in: r, tint: nil, fg: fg)
        case .pixelate:
            let cell: CGFloat = 6
            for i in 0..<3 { for j in 0..<3 where (i + j) % 2 == 0 {
                NSBezierPath(rect: CGRect(x: cx - 9 + CGFloat(i) * cell, y: cy - 9 + CGFloat(j) * cell, width: cell, height: cell)).fill()
            } }
            let frame = NSBezierPath(rect: CGRect(x: cx - 9, y: cy - 9, width: 18, height: 18))
            frame.lineWidth = 1.5; frame.stroke()
        case .crop:
            crop(cx: cx, cy: cy)
        }
    }

    private static func pen(cx: CGFloat, cy: CGFloat, chisel: Bool) {
        // 45도 기울어진 펜: 몸통 + 촉
        let t = NSAffineTransform()
        t.translateX(by: cx, yBy: cy)
        t.rotate(byDegrees: -45)
        let body = NSBezierPath(roundedRect: CGRect(x: -3, y: -6, width: 17, height: 12), xRadius: 1.5, yRadius: 1.5)
        let neck = NSBezierPath()
        neck.move(to: CGPoint(x: -3, y: -5)); neck.line(to: CGPoint(x: -8, y: -3.5))
        neck.line(to: CGPoint(x: -8, y: 3.5)); neck.line(to: CGPoint(x: -3, y: 5)); neck.close()
        let tip = NSBezierPath()
        if chisel {
            tip.move(to: CGPoint(x: -8, y: -3.5)); tip.line(to: CGPoint(x: -13, y: -3.5)); tip.line(to: CGPoint(x: -11, y: 2.5))
            tip.line(to: CGPoint(x: -8, y: 3.5)); tip.close()
        } else {
            tip.move(to: CGPoint(x: -8, y: -2.5)); tip.line(to: CGPoint(x: -13, y: 0)); tip.line(to: CGPoint(x: -8, y: 2.5)); tip.close()
        }
        for p in [body, neck, tip] { p.transform(using: t as AffineTransform); p.fill() }
    }

    private static func crop(cx: CGFloat, cy: CGFloat) {
        let p = NSBezierPath()
        // 왼쪽 위 ㄱ자
        p.move(to: CGPoint(x: cx - 11, y: cy - 6)); p.line(to: CGPoint(x: cx + 6, y: cy - 6)); p.line(to: CGPoint(x: cx + 6, y: cy + 6))
        // 오른쪽 아래 ㄴ자
        p.move(to: CGPoint(x: cx - 6, y: cy - 11)); p.line(to: CGPoint(x: cx - 6, y: cy + 6)); p.line(to: CGPoint(x: cx + 11, y: cy + 6))
        p.lineWidth = 3.2
        p.lineJoinStyle = .miter
        p.stroke()
        let plus = NSBezierPath()
        plus.move(to: CGPoint(x: cx + 6, y: cy + 8)); plus.line(to: CGPoint(x: cx + 6, y: cy + 13))
        plus.move(to: CGPoint(x: cx + 3.5, y: cy + 10.5)); plus.line(to: CGPoint(x: cx + 8.5, y: cy + 10.5))
        plus.lineWidth = 2.4
        plus.stroke()
    }

    /// 압정.
    static func pin(in r: CGRect, color fg: NSColor, pinned: Bool) {
        let t = NSAffineTransform()
        t.translateX(by: r.midX + 1, yBy: r.midY - 1)
        t.rotate(byDegrees: pinned ? 0 : 45)
        fg.setFill(); fg.setStroke()
        let head = NSBezierPath(roundedRect: CGRect(x: -5, y: -12, width: 10, height: 4), xRadius: 1.5, yRadius: 1.5)
        let body = NSBezierPath()
        body.move(to: CGPoint(x: -3.5, y: -8)); body.line(to: CGPoint(x: 3.5, y: -8)); body.line(to: CGPoint(x: 4.5, y: -2))
        body.line(to: CGPoint(x: 8, y: 1)); body.line(to: CGPoint(x: -8, y: 1)); body.line(to: CGPoint(x: -4.5, y: -2)); body.close()
        let needle = NSBezierPath()
        needle.move(to: CGPoint(x: 0, y: 1)); needle.line(to: CGPoint(x: 0, y: 12))
        needle.lineWidth = 2; needle.lineCapStyle = .round
        for p in [head, body] { p.transform(using: t as AffineTransform); p.fill() }
        needle.transform(using: t as AffineTransform); needle.stroke()
    }

    /// 색 버튼: 흰 테두리 원 안에 현재 색.
    static func colorWell(_ color: NSColor, in r: CGRect, ringColor: NSColor = NSColor(white: 0.93, alpha: 1)) {
        let c = CGPoint(x: r.midX, y: r.midY)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 1.5
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.set()
        ringColor.setFill()
        NSBezierPath(ovalIn: CGRect(x: c.x - 12, y: c.y - 12, width: 24, height: 24)).fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 0.72, alpha: 1).setStroke()
        let inner = NSBezierPath(ovalIn: CGRect(x: c.x - 9.5, y: c.y - 9.5, width: 19, height: 19))
        inner.lineWidth = 1
        inner.stroke()
        color.setFill()
        NSBezierPath(ovalIn: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)).fill()
    }

    /// 사용자 색: 무지개 원.
    static func customColorWell(in r: CGRect) {
        let c = CGPoint(x: r.midX, y: r.midY)
        NSColor(white: 0.93, alpha: 1).setFill()
        NSBezierPath(ovalIn: CGRect(x: c.x - 12, y: c.y - 12, width: 24, height: 24)).fill()
        let steps = 36
        for i in 0..<steps {
            let a0 = CGFloat(i) / CGFloat(steps) * 360, a1 = CGFloat(i + 1) / CGFloat(steps) * 360 + 1
            let seg = NSBezierPath()
            seg.move(to: c)
            seg.appendArc(withCenter: c, radius: 9, startAngle: a0, endAngle: a1)
            seg.close()
            NSColor(hue: CGFloat(i) / CGFloat(steps), saturation: 0.9, brightness: 1, alpha: 1).setFill()
            seg.fill()
        }
        NSColor.white.setFill()
        NSBezierPath(ovalIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)).fill()
    }

    /// 굵기 버튼: 흰 원 안에 회색 사선.
    static func sizeWell(index: Int, in r: CGRect) {
        let c = CGPoint(x: r.midX, y: r.midY)
        colorWell(NSColor(white: 0.97, alpha: 1), in: r)
        slash(index: index, center: c, color: NSColor(white: 0.33, alpha: 1), length: 6)
    }

    /// 굵기 하위 열 항목: 점점 굵어지는 사선.
    static func slash(index: Int, center c: CGPoint, color: NSColor, length: CGFloat = 7) {
        let p = NSBezierPath()
        p.move(to: CGPoint(x: c.x - length, y: c.y + length)); p.line(to: CGPoint(x: c.x + length, y: c.y - length))
        p.lineWidth = [1, 2, 3.5, 5, 7][min(max(index, 0), 4)]
        p.lineCapStyle = index >= 3 ? .butt : .round
        color.setStroke()
        p.stroke()
    }

    /// 묶음 버튼 오른쪽 아래의 작은 삼각형.
    static func cornerTriangle(in r: CGRect, color: NSColor) {
        let s = ColumnLayout.triangleSize
        let p = NSBezierPath()
        p.move(to: CGPoint(x: r.maxX - 4, y: r.maxY - 4 - s))
        p.line(to: CGPoint(x: r.maxX - 4, y: r.maxY - 4))
        p.line(to: CGPoint(x: r.maxX - 4 - s, y: r.maxY - 4))
        p.close()
        color.setFill()
        p.fill()
    }

    /// 저장 버튼의 격자 아이콘(2×2).
    static func grid(in r: CGRect, color: NSColor) {
        color.setFill()
        let s: CGFloat = 5.5, g: CGFloat = 1
        for i in 0..<2 { for j in 0..<2 {
            NSBezierPath(rect: CGRect(x: r.minX + CGFloat(i) * (s + g), y: r.minY + CGFloat(j) * (s + g), width: s, height: s)).fill()
        } }
    }

    /// 점선 사각형 + 오른쪽 아래 십자(화면 캡처 아이콘).
    static func captureArea(in r: CGRect, color: NSColor) {
        color.setStroke()
        let p = NSBezierPath(rect: r.insetBy(dx: 1, dy: 1))
        p.lineWidth = 1.6
        p.setLineDash([2.4, 1.6], count: 2, phase: 0)
        p.stroke()
        let plus = NSBezierPath()
        plus.move(to: CGPoint(x: r.maxX, y: r.maxY - 3.5)); plus.line(to: CGPoint(x: r.maxX, y: r.maxY + 3.5))
        plus.move(to: CGPoint(x: r.maxX - 3.5, y: r.maxY)); plus.line(to: CGPoint(x: r.maxX + 3.5, y: r.maxY))
        plus.lineWidth = 1.6
        plus.stroke()
    }

    /// 아래로 향한 작은 삼각형(▾).
    static func downTriangle(center c: CGPoint, width w: CGFloat, color: NSColor) {
        let p = NSBezierPath()
        p.move(to: CGPoint(x: c.x - w / 2, y: c.y - w / 4))
        p.line(to: CGPoint(x: c.x + w / 2, y: c.y - w / 4))
        p.line(to: CGPoint(x: c.x, y: c.y + w / 3))
        p.close()
        color.setFill()
        p.fill()
    }

    /// SF Symbol 을 색을 입혀 그린다.
    static func symbol(_ name: String, in r: CGRect, color: NSColor, pointSize: CGFloat, weight: NSFont.Weight = .regular) {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        let s = img.size
        img.draw(in: CGRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// 직접 그리는 버튼. NSButton 이라 접근성 누르기(AXPress)와 도움말이 그대로 된다.
class DrawnButton: NSButton {
    var drawer: ((DrawnButton, CGRect) -> Void)?

    init(help: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        toolTip = help
        setAccessibilityHelp(help)
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) { drawer?(self, bounds) }

    /// NSButton 은 접근성 틀을 1pt 씩 넓혀 알린다. 그린 크기 그대로 알린다(Skitch 와 좌표 비교용).
    override func accessibilityFrame() -> NSRect {
        guard let window else { return super.accessibilityFrame() }
        return window.convertToScreen(convert(bounds, to: nil))
    }
}
