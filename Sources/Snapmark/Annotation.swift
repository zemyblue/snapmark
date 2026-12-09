import AppKit

/// 주석 모양. 좌표는 모두 이미지 픽셀, 원점은 왼쪽 위.
enum Shape {
    case arrow(CGPoint, CGPoint)
    case line(CGPoint, CGPoint)
    case rectangle(CGRect)
    case roundedRectangle(CGRect)
    case ellipse(CGRect)
    case marker([CGPoint])
    case highlighter([CGPoint])
    /// 왼쪽 위 기준점, 글, 글자 크기(픽셀), 줄바꿈 폭(픽셀, nil 이면 글에 맞춤)
    case text(CGPoint, String, CGFloat, CGFloat?)
    /// 종류, 원 가운데, 반지름(픽셀), 꼬리 끝(끌었을 때만)
    case stamp(StampKind, CGPoint, CGFloat, CGPoint?)
    case pixelate(CGRect)
}

struct Annotation {
    var id = UUID()
    var shape: Shape
    var color: NSColor
    /// 선 굵기(픽셀)
    var width: CGFloat
    /// 스탬프 옆 검은 띠에 쓴 글(스탬프만, 없으면 nil).
    var stampText: String? = nil

    var isStamp: Bool {
        if case .stamp = shape { return true }
        return false
    }

    var isText: Bool {
        if case .text = shape { return true }
        return false
    }

    var bounds: CGRect {
        switch shape {
        case let .arrow(a, b):
            let pad = Arrow.headHalfWidth(width) + width
            return CGRect(p1: a, p2: b).insetBy(dx: -pad, dy: -pad)
        case let .line(a, b):
            return CGRect(p1: a, p2: b).insetBy(dx: -width, dy: -width)
        case let .rectangle(r), let .roundedRectangle(r), let .ellipse(r):
            return r.standardized.insetBy(dx: -width, dy: -width)
        case let .marker(pts):
            return CGRect(points: pts).insetBy(dx: -Marker.width(width), dy: -Marker.width(width))
        case let .highlighter(pts):
            let w = Highlighter.width(width)
            return CGRect(points: pts).insetBy(dx: -w, dy: -w)
        case .text:
            return textBox!.insetBy(dx: -textPad, dy: -textPad)
        case let .stamp(_, c, r, tip):
            var rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            if let tip { rect = rect.union(CGRect(origin: tip, size: .zero)) }
            if let t = stampText { rect = rect.union(StampLabel.layout(center: c, radius: r, text: t).pill) }
            return rect.insetBy(dx: -r * 0.12, dy: -r * 0.12)
        case let .pixelate(r):
            return r.standardized
        }
    }

    /// 글이 차지하는 상자(픽셀). 줄바꿈 폭이 있으면 그 폭.
    var textBox: CGRect? {
        guard case let .text(origin, string, fontSize, wrap) = shape else { return nil }
        return CGRect(origin: origin, size: TextStyle.boxSize(string, fontSize: fontSize, wrap: wrap))
    }

    /// 글 상자 둘레 여유(테두리 글자가 넘치는 만큼).
    var textPad: CGFloat {
        if case let .text(_, _, fs, _) = shape { return fs * 0.15 }
        return 0
    }

    func hitTest(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        let tol = tolerance + width / 2
        switch shape {
        case let .arrow(a, b):
            return p.distance(toSegment: a, b) <= tolerance + Arrow.headHalfWidth(width)
        case let .line(a, b):
            return p.distance(toSegment: a, b) <= tol
        case let .rectangle(r), let .roundedRectangle(r):
            let r = r.standardized
            return r.insetBy(dx: -tol, dy: -tol).contains(p) && !r.insetBy(dx: tol, dy: tol).contains(p)
        case let .ellipse(r):
            let r = r.standardized
            guard r.width > 0, r.height > 0 else { return false }
            let nx = (p.x - r.midX) / (r.width / 2), ny = (p.y - r.midY) / (r.height / 2)
            let d = (nx * nx + ny * ny).squareRoot()
            let scale = tol / min(r.width / 2, r.height / 2)
            return abs(d - 1) <= max(scale, 0.05)
        case let .marker(pts):
            return pts.polylineDistance(to: p) <= tolerance + Marker.width(width) / 2
        case let .highlighter(pts):
            return pts.polylineDistance(to: p) <= tolerance + Highlighter.width(width) / 2
        case let .stamp(_, c, r, tip):
            if p.distance(to: c) <= r + tolerance { return true }
            if let t = stampText, StampLabel.layout(center: c, radius: r, text: t).pill.insetBy(dx: -tolerance, dy: -tolerance).contains(p) { return true }
            if let tip { return p.distance(toSegment: c, tip) <= tolerance + r * 0.3 }
            return false
        case .text, .pixelate:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        }
    }

    func translated(dx: CGFloat, dy: CGFloat) -> Annotation {
        var copy = self
        copy.shape = shape.mapPoints { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        return copy
    }

    func scaled(_ s: CGFloat) -> Annotation {
        var copy = self
        copy.width = width * s
        var shape = self.shape.mapPoints { CGPoint(x: $0.x * s, y: $0.y * s) }
        if case let .text(o, str, fs, wrap) = shape { shape = .text(o, str, fs * s, wrap.map { $0 * s }) }
        if case let .stamp(k, c, r, tip) = shape { shape = .stamp(k, c, r * s, tip) }
        copy.shape = shape
        return copy
    }

    /// 이미지 뒤집기·회전처럼 점을 옮기는 변환. 글은 차지하는 사각형을 옮겨 새 왼쪽 위를 잡는다.
    func transformed(_ f: (CGPoint) -> CGPoint) -> Annotation {
        var copy = self
        if case let .text(o, str, fs, wrap) = shape {
            let size = TextStyle.boxSize(str, fontSize: fs, wrap: wrap)
            let moved = CGRect(p1: f(o), p2: f(CGPoint(x: o.x + size.width, y: o.y + size.height)))
            let c = CGPoint(x: moved.midX, y: moved.midY)
            copy.shape = .text(CGPoint(x: c.x - size.width / 2, y: c.y - size.height / 2), str, fs, wrap)
        } else {
            copy.shape = shape.mapPoints(f)
        }
        return copy
    }
}

extension Shape {
    func mapPoints(_ f: (CGPoint) -> CGPoint) -> Shape {
        func mr(_ r: CGRect) -> CGRect { CGRect(p1: f(r.origin), p2: f(CGPoint(x: r.maxX, y: r.maxY))) }
        switch self {
        case let .arrow(a, b): return .arrow(f(a), f(b))
        case let .line(a, b): return .line(f(a), f(b))
        case let .rectangle(r): return .rectangle(mr(r))
        case let .roundedRectangle(r): return .roundedRectangle(mr(r))
        case let .ellipse(r): return .ellipse(mr(r))
        case let .marker(pts): return .marker(pts.map(f))
        case let .highlighter(pts): return .highlighter(pts.map(f))
        case let .text(o, s, fs, wrap): return .text(f(o), s, fs, wrap)
        case let .stamp(k, c, r, tip): return .stamp(k, f(c), r, tip.map(f))
        case let .pixelate(r): return .pixelate(mr(r))
        }
    }
}

// MARK: - 그리기

enum Arrow {
    // Skitch 2.9 "보통" 크기(선 굵기 w = 3pt)에서 잰 값(SPEC §1-4): 머리 길이 40pt, 머리 폭 37.5pt,
    // 머리 쪽 몸통 폭 16pt, 꼬리 폭 2.5pt. 머리 크기는 화살표 길이와 상관없이 같다.
    static let headLengthFactor: CGFloat = 13.3
    static let headHalfFactor: CGFloat = 6.25
    static let neckHalfFactor: CGFloat = 2.67
    static let tailHalfFactor: CGFloat = 0.42
    /// 몸통이 굵어지는 곡선(꼬리 0 → 목 1 에서 폭 비율 = u^지수). 잰 폭에 맞춘 값.
    static let shaftExponent: CGFloat = 1.5
    /// 화살표가 이보다 짧으면(머리 길이의 배수) 머리·몸통을 함께 줄인다.
    static let minLengthHeads: CGFloat = 2.5
    static let shaftSamples = 16

    static func headHalfWidth(_ w: CGFloat) -> CGFloat { w * headHalfFactor }
    static func headLength(_ w: CGFloat) -> CGFloat { w * headLengthFactor }

    /// 꼬리는 가늘고 머리 쪽으로 점점 굵어지는 쐐기 몸통 + 큰 삼각형 머리.
    static func path(from a: CGPoint, to b: CGPoint, width w: CGFloat) -> NSBezierPath {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = max((dx * dx + dy * dy).squareRoot(), 0.001)
        let ux = dx / len, uy = dy / len
        let nx = -uy, ny = ux
        let k = min(1, len / (headLength(w) * minLengthHeads))
        let headLen = headLength(w) * k, headHalf = headHalfWidth(w) * k
        let neckHalf = w * neckHalfFactor * k, tailHalf = w * tailHalfFactor * k
        let shaftLen = len - headLen
        func pt(_ u: CGFloat, _ side: CGFloat) -> CGPoint { CGPoint(x: a.x + ux * u + nx * side, y: a.y + uy * u + ny * side) }
        func half(_ t: CGFloat) -> CGFloat { tailHalf + (neckHalf - tailHalf) * pow(t, shaftExponent) }
        let path = NSBezierPath()
        path.move(to: pt(0, tailHalf))
        for i in 1...shaftSamples { let t = CGFloat(i) / CGFloat(shaftSamples); path.line(to: pt(shaftLen * t, half(t))) }
        path.line(to: pt(shaftLen, headHalf))
        path.line(to: b)
        path.line(to: pt(shaftLen, -headHalf))
        for i in stride(from: shaftSamples, through: 0, by: -1) { let t = CGFloat(i) / CGFloat(shaftSamples); path.line(to: pt(shaftLen * t, -half(t))) }
        path.close()
        path.lineJoinStyle = .miter
        return path
    }
}

enum Highlighter {
    /// Skitch "보통"(w 3pt)에서 하이라이터 폭 7pt.
    static func width(_ w: CGFloat) -> CGFloat { w * 7 / 3 }
}

enum Marker {
    /// Skitch "보통"(w 3pt)에서 마커 굵기 약 3.8pt.
    static func width(_ w: CGFloat) -> CGFloat { w * 1.27 }
}

enum TextStyle {
    static func font(_ size: CGFloat) -> NSFont { NSFont.systemFont(ofSize: size, weight: .heavy) }

    static func outlineColor(for color: NSColor) -> NSColor {
        let c = color.usingColorSpace(.sRGB) ?? color
        let lum = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
        return lum > 0.85 ? NSColor(white: 0.1, alpha: 1) : .white
    }

    static func attributed(_ s: String, color: NSColor, fontSize: CGFloat, outline: Bool = false) -> NSAttributedString {
        var attrs: [NSAttributedString.Key: Any] = [.font: font(fontSize), .foregroundColor: color]
        if outline {
            attrs[.strokeColor] = outlineColor(for: color)
            attrs[.strokeWidth] = 22 // 글자 크기의 22% 굵기로 테두리
        }
        return NSAttributedString(string: s, attributes: attrs)
    }

    /// 글을 늘어놓은 크기. 줄바꿈 폭이 있으면 그 폭에서 줄을 나누고, 폭은 그 값을 쓴다.
    /// 그리기·차지하는 자리·입력 칸이 모두 이 값을 써서 확정할 때 글이 움직이지 않는다.
    static let layout: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    static func boxSize(_ s: String, fontSize: CGFloat, wrap: CGFloat?) -> CGSize {
        // 끝 줄바꿈 뒤 빈 줄도 높이에 넣는다.
        let measured = s.isEmpty || s.hasSuffix("\n") ? s + " " : s
        let r = attributed(measured, color: .black, fontSize: fontSize)
            .boundingRect(with: CGSize(width: wrap ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                          options: layout)
        return CGSize(width: wrap ?? ceil(r.width), height: ceil(r.height))
    }
}

/// 주석 그림자(글·마커 등).
private func withShadow(_ scale: CGFloat, _ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
    shadow.shadowBlurRadius = 3 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -1.2 * scale)
    shadow.set()
    body()
    NSGraphicsContext.restoreGraphicsState()
}

/// 화살표 그림자. Skitch 2.9 에서 잰 값: 아래로 약 2pt, 4pt 안에서 사라짐, 가장자리에서 약 28% 어두워짐.
private func withArrowShadow(_ scale: CGFloat, _ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(ShapeStyle.arrowShadowAlpha)
    shadow.shadowBlurRadius = ShapeStyle.arrowShadowBlur * scale
    shadow.shadowOffset = NSSize(width: 0, height: -ShapeStyle.arrowShadowOffset * scale)
    shadow.set()
    body()
    NSGraphicsContext.restoreGraphicsState()
}

/// 도형 모양 값. Skitch 2.9 캡처를 재서 정했다(SPEC §1-3).
enum ShapeStyle {
    static let arrowShadowAlpha: CGFloat = 0.42
    static let arrowShadowBlur: CGFloat = 3
    static let arrowShadowOffset: CGFloat = 2

    static func roundedRadius(_ r: CGRect, width: CGFloat, pixelScale: CGFloat) -> CGFloat {
        min(min(r.width, r.height) * 0.25, 14 * pixelScale + width)
    }
}

extension Annotation {
    /// 뒤집힌(왼쪽 위 원점) 현재 그래픽 문맥에 이미지 픽셀 좌표로 그린다.
    /// - pixelScale: 1포인트당 픽셀 수(레티나 캡처는 2). 그림자·테두리 굵기에 쓴다.
    /// - shadow: false 면 화살표 그림자를 뺀다(Skitch 는 고른 화살표의 그림자를 감춘다).
    /// - stampTextVisible: false 면 스탬프 띠의 글만 빼고 그린다(그 자리에 입력 칸이 있을 때).
    func draw(pixelated: NSImage?, imageSize: CGSize, pixelScale: CGFloat, shadow: Bool = true, stampTextVisible: Bool = true) {
        switch shape {
        case let .arrow(a, b):
            // Skitch: 흰 테두리 없이 그림자만
            let path = Arrow.path(from: a, to: b, width: width)
            if shadow {
                withArrowShadow(pixelScale) { color.setFill(); path.fill() }
            }
            color.setFill()
            path.fill()

        case .line, .rectangle, .roundedRectangle, .ellipse:
            // Skitch: 흰 테두리도 그림자도 없는 납작한 선
            guard let path = outlinePath(pixelScale: pixelScale) else { return }
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            color.setStroke()
            path.lineWidth = width
            path.stroke()

        case let .marker(pts):
            // Skitch: 그림자 없음
            let path = NSBezierPath.smooth(pts)
            path.lineWidth = Marker.width(width)
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            color.setStroke()
            path.stroke()

        case let .highlighter(pts):
            let path = NSBezierPath.smooth(pts)
            path.lineWidth = Highlighter.width(width)
            path.lineCapStyle = .square
            path.lineJoinStyle = .round
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .multiply
            color.withAlphaComponent(0.45).setStroke()
            path.stroke()
            NSGraphicsContext.restoreGraphicsState()

        case let .text(origin, string, fontSize, wrap):
            let rect = CGRect(origin: origin, size: TextStyle.boxSize(string, fontSize: fontSize, wrap: wrap))
            withShadow(pixelScale) {
                TextStyle.attributed(string, color: color, fontSize: fontSize, outline: true).draw(with: rect, options: TextStyle.layout)
            }
            TextStyle.attributed(string, color: color, fontSize: fontSize).draw(with: rect, options: TextStyle.layout)

        case let .stamp(kind, c, r, tip):
            if let t = stampText { StampLabel.draw(center: c, radius: r, text: t, showText: stampTextVisible, shadowScale: pixelScale) }
            StampArt.draw(kind, center: c, radius: r, tip: tip, shadowScale: pixelScale)

        case let .pixelate(r):
            guard let pixelated else { return }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: r.standardized).addClip()
            pixelated.draw(in: CGRect(origin: .zero, size: imageSize), from: .zero,
                           operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// 모양의 기본 선(그리기와 고른 표시가 함께 쓴다). 화살표는 다각형 외곽.
    func outlinePath(pixelScale: CGFloat) -> NSBezierPath? {
        switch shape {
        case let .arrow(a, b): return Arrow.path(from: a, to: b, width: width)
        case let .line(a, b):
            let path = NSBezierPath(); path.move(to: a); path.line(to: b); return path
        case let .rectangle(r), let .pixelate(r): return NSBezierPath(rect: r.standardized)
        case let .roundedRectangle(r):
            let r = r.standardized, radius = ShapeStyle.roundedRadius(r, width: width, pixelScale: pixelScale)
            return NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        case let .ellipse(r): return NSBezierPath(ovalIn: r.standardized)
        case let .marker(pts), let .highlighter(pts): return NSBezierPath.smooth(pts)
        case .stamp, .text: return nil
        }
    }

    /// 스탬프 기본 반지름(픽셀).
    static func stampRadius(pixelScale: CGFloat) -> CGFloat { Palette.stampRadius * pixelScale }
}

// MARK: - 기하 도우미

extension CGRect {
    init(p1: CGPoint, p2: CGPoint) {
        self.init(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p1.x - p2.x), height: abs(p1.y - p2.y))
    }

    init(points: [CGPoint]) {
        guard let first = points.first else { self = .zero; return }
        var r = CGRect(origin: first, size: .zero)
        for p in points.dropFirst() { r = r.union(CGRect(origin: p, size: .zero)) }
        self = r
    }
}

extension CGPoint {
    func distance(to p: CGPoint) -> CGFloat { ((x - p.x) * (x - p.x) + (y - p.y) * (y - p.y)).squareRoot() }

    func distance(toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return distance(to: a) }
        let t = max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / len2))
        return distance(to: CGPoint(x: a.x + t * dx, y: a.y + t * dy))
    }
}

extension Array where Element == CGPoint {
    func polylineDistance(to p: CGPoint) -> CGFloat {
        guard let first else { return .infinity }
        if count == 1 { return p.distance(to: first) }
        var best = CGFloat.infinity
        for i in 0..<(count - 1) { best = Swift.min(best, p.distance(toSegment: self[i], self[i + 1])) }
        return best
    }
}

extension NSBezierPath {
    /// 점들을 부드러운 곡선으로 잇는다(중점 이차 곡선).
    static func smooth(_ pts: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        guard let first = pts.first else { return path }
        path.move(to: first)
        if pts.count == 1 { path.line(to: first); return path }
        if pts.count == 2 { path.line(to: pts[1]); return path }
        for i in 1..<(pts.count - 1) {
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            path.curve(to: mid, controlPoint1: pts[i], controlPoint2: pts[i])
        }
        path.line(to: pts[pts.count - 1])
        return path
    }
}

// MARK: - 손잡이로 고치기 (Skitch 2.9 를 켜서 확인한 동작, SPEC §1-2)

/// 고른 주석의 손잡이.
enum EditHandle: Hashable {
    /// 화살표·선 끝점(0 시작, 1 끝).
    case end(Int)
    /// 도형·모자이크 모서리. 변 손잡이는 없다.
    case box(CropHandle)
    /// 마커·하이라이터: 오른쪽 아래 점 하나로 통째로 키우고 줄인다.
    case scale
    /// 스탬프: 둘레 원 위의 점으로 꼬리 방향을 돌린다.
    case stampTail
}

extension Annotation {
    /// 손잡이와 그 자리(이미지 픽셀). 글은 글 상자 손잡이를 따로 쓴다.
    var editHandles: [(EditHandle, CGPoint)] {
        switch shape {
        case let .arrow(a, b), let .line(a, b):
            return [(.end(0), a), (.end(1), b)]
        case let .rectangle(r), let .roundedRectangle(r), let .ellipse(r), let .pixelate(r):
            let r = r.standardized
            return EditStyle.boxHandles.map { (.box($0), $0.point(in: r)) }
        case .marker, .highlighter:
            return [(.scale, CGPoint(x: bounds.maxX, y: bounds.maxY))]
        case let .stamp(_, c, r, tip):
            return [(.stampTail, EditStyle.ringPoint(center: c, radius: r, tip: tip))]
        case .text:
            return []
        }
    }

    /// 마커·하이라이터를 키우고 줄일 때 움직이지 않는 점(차지하는 자리의 왼쪽 위).
    var scaleAnchor: CGPoint { CGPoint(x: bounds.minX, y: bounds.minY) }

    /// 끌기를 시작할 때의 주석(self)에서 손잡이 h 를 p 로 옮긴 결과. keepShape 는 Shift.
    func moving(_ h: EditHandle, to p: CGPoint, keepShape: Bool) -> Annotation {
        var copy = self
        switch (shape, h) {
        case let (.arrow(a, b), .end(i)), let (.line(a, b), .end(i)):
            let fixed = i == 0 ? b : a
            let q = keepShape ? EditStyle.snapAngle(p, from: fixed) : p
            let (na, nb) = i == 0 ? (q, b) : (a, q)
            if case .arrow = shape { copy.shape = .arrow(na, nb) } else { copy.shape = .line(na, nb) }
        case let (.rectangle(r), .box(c)):
            copy.shape = .rectangle(EditStyle.resize(r.standardized, c, to: p, square: keepShape))
        case let (.roundedRectangle(r), .box(c)):
            copy.shape = .roundedRectangle(EditStyle.resize(r.standardized, c, to: p, square: keepShape))
        case let (.ellipse(r), .box(c)):
            copy.shape = .ellipse(EditStyle.resize(r.standardized, c, to: p, square: keepShape))
        case let (.pixelate(r), .box(c)):
            copy.shape = .pixelate(EditStyle.resize(r.standardized, c, to: p, square: keepShape))
        case let (.marker(pts), .scale), let (.highlighter(pts), .scale):
            // 왼쪽 위를 고정하고, 고정점에서 마우스까지 거리의 비율로 선과 굵기를 함께 키운다.
            let o = scaleAnchor, start = editHandles[0].1
            let k = max(EditStyle.minScale, p.distance(to: o) / max(start.distance(to: o), 1))
            let moved = pts.map { CGPoint(x: o.x + ($0.x - o.x) * k, y: o.y + ($0.y - o.y) * k) }
            if case .marker = shape { copy.shape = .marker(moved) } else { copy.shape = .highlighter(moved) }
            copy.width = width * k
        case let (.stamp(k, c, r, _), .stampTail):
            // Skitch: 꼬리 길이는 늘 같고 방향만 바뀐다.
            copy.shape = .stamp(k, c, r, EditStyle.tailTip(center: c, radius: r, toward: p))
        default:
            break
        }
        return copy
    }

    /// 고른 주석 위에 겹쳐 그리는 파란 선의 모양(이미지 픽셀).
    /// Skitch: 화살표는 몸통과 머리 외곽 전체, 도형·선·마커는 그 선 위, 스탬프는 둘레 원.
    func selectionPath(pixelScale: CGFloat) -> NSBezierPath? {
        if case let .stamp(_, c, r, _) = shape {
            let rr = r * EditStyle.ringFactor
            return NSBezierPath(ovalIn: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2))
        }
        return outlinePath(pixelScale: pixelScale)
    }
}

/// 손잡이 계산.
enum EditStyle {
    /// 도형은 네 모서리만(Skitch 와 같이 변 손잡이 없음).
    static let boxHandles: [CropHandle] = CropHandle.allCases.filter { $0.isCorner }
    static let minScale: CGFloat = 0.1
    /// 스탬프 둘레 원 반지름(스탬프 반지름의 배수, Skitch 80pt / 32pt).
    static let ringFactor: CGFloat = 2.5
    /// 꼬리가 없던 스탬프에 새로 붙이는 꼬리 길이(반지름 배수). Skitch 꼬리 끝 = 색 테두리 반지름의 1.83배 ≈ 1.6r.
    static let defaultTailFactor: CGFloat = 1.6
    static let minTailFactor: CGFloat = 1.2
    /// 꼬리 없는 스탬프의 둘레 점 방향(오른쪽 아래 45도).
    static let defaultTailAngle: CGFloat = .pi / 4

    /// 정해진 길이의 꼬리 끝(p 쪽 방향).
    static func tailTip(center c: CGPoint, radius r: CGFloat, toward p: CGPoint) -> CGPoint {
        let a = atan2(p.y - c.y, p.x - c.x), len = r * defaultTailFactor
        return CGPoint(x: c.x + cos(a) * len, y: c.y + sin(a) * len)
    }

    /// 스탬프 둘레 원 위 손잡이: 꼬리 방향.
    static func ringPoint(center c: CGPoint, radius r: CGFloat, tip: CGPoint?) -> CGPoint {
        let a = tip.map { atan2($0.y - c.y, $0.x - c.x) } ?? defaultTailAngle
        return CGPoint(x: c.x + cos(a) * r * ringFactor, y: c.y + sin(a) * r * ringFactor)
    }

    /// 45도 단위로 맞춘 점.
    static func snapAngle(_ p: CGPoint, from s: CGPoint) -> CGPoint {
        let dx = p.x - s.x, dy = p.y - s.y
        let len = (dx * dx + dy * dy).squareRoot()
        let step = CGFloat.pi / 4
        let a = (atan2(dy, dx) / step).rounded() * step
        return CGPoint(x: s.x + cos(a) * len, y: s.y + sin(a) * len)
    }

    /// 모서리 손잡이를 옮긴 새 상자. 반대쪽 모서리는 그대로. square 면 짧은 쪽에 맞춘 정사각형.
    static func resize(_ r: CGRect, _ h: CropHandle, to p: CGPoint, square: Bool) -> CGRect {
        let far = CGRect(x: -1e7, y: -1e7, width: 2e7, height: 2e7)
        var n = h.resized(r, to: p, within: far)
        if square, h.isCorner {
            let side = min(n.width, n.height)
            n = CGRect(x: h.x < 0 ? r.maxX - side : r.minX, y: h.y < 0 ? r.maxY - side : r.minY, width: side, height: side)
        }
        return n
    }
}

// MARK: - 스탬프 옆 글 띠

/// Skitch 스탬프 글: 스탬프 오른쪽에 붙는 검은 알약 띠와 흰 글자.
/// 사용자가 보낸 Skitch 화면에서 잰 비율(R = 색 테두리 바깥 반지름): 띠 바깥 높이 1.33R(흰 테두리 0.08R 포함),
/// 띠 세로 가운데 = 스탬프 가운데, 글 시작 = 가운데에서 1.55R, 글자 높이 약 0.6R. 오른쪽 여백은 [추정].
enum StampLabel {
    static let heightFactor: CGFloat = 1.33
    static let borderFactor: CGFloat = 0.08
    static let textStartFactor: CGFloat = 1.55
    static let fontFactor: CGFloat = 0.6
    static let rightPadFactor: CGFloat = 0.9
    static let fill = NSColor(srgbRed: 0.02, green: 0.024, blue: 0.031, alpha: 1)

    static func font(radius r: CGFloat) -> NSFont {
        NSFont.systemFont(ofSize: r * StampTail.ringFactor * fontFactor, weight: .medium)
    }

    static func attributed(_ text: String, radius r: CGFloat) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font(radius: r), .foregroundColor: NSColor.white])
    }

    /// 띠(바깥, 흰 테두리 포함)와 글 자리(이미지 픽셀).
    static func layout(center c: CGPoint, radius r: CGFloat, text: String) -> (pill: CGRect, textRect: CGRect) {
        let R = r * StampTail.ringFactor
        let h = R * heightFactor
        let size = attributed(text.isEmpty ? " " : text, radius: r).size()
        let textX = c.x + R * textStartFactor
        let right = textX + ceil(size.width) + R * rightPadFactor
        let pill = CGRect(x: c.x, y: c.y - h / 2, width: right - c.x, height: h)
        let textRect = CGRect(x: textX, y: c.y - size.height / 2, width: ceil(size.width), height: size.height)
        return (pill, textRect)
    }

    static func draw(center c: CGPoint, radius r: CGFloat, text: String, showText: Bool, shadowScale: CGFloat) {
        let (pill, textRect) = layout(center: c, radius: r, text: text)
        let R = r * StampTail.ringFactor, border = R * borderFactor
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.4)
        shadow.shadowBlurRadius = max(r * 0.1, 2 * shadowScale)
        shadow.shadowOffset = NSSize(width: 0, height: -max(r * 0.06, 1.5 * shadowScale))
        shadow.set()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        NSGraphicsContext.restoreGraphicsState()
        let inner = pill.insetBy(dx: border, dy: border)
        fill.setFill()
        NSBezierPath(roundedRect: inner, xRadius: inner.height / 2, yRadius: inner.height / 2).fill()
        if showText { attributed(text, radius: r).draw(at: textRect.origin) }
    }
}
