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
            return CGRect(points: pts).insetBy(dx: -width, dy: -width)
        case let .highlighter(pts):
            let w = Highlighter.width(width)
            return CGRect(points: pts).insetBy(dx: -w, dy: -w)
        case .text:
            return textBox!.insetBy(dx: -textPad, dy: -textPad)
        case let .stamp(_, c, r, tip):
            var rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            if let tip { rect = rect.union(CGRect(origin: tip, size: .zero)) }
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
            return pts.polylineDistance(to: p) <= tol
        case let .highlighter(pts):
            return pts.polylineDistance(to: p) <= tolerance + Highlighter.width(width) / 2
        case let .stamp(_, c, r, tip):
            if p.distance(to: c) <= r + tolerance { return true }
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
    static func headHalfWidth(_ w: CGFloat) -> CGFloat { w * 1.9 + 4 }
    static func headLength(_ w: CGFloat) -> CGFloat { w * 3.4 + 8 }

    /// 꼬리는 가늘고 머리 쪽으로 굵어지는 화살표 다각형.
    static func path(from a: CGPoint, to b: CGPoint, width w: CGFloat) -> NSBezierPath {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = max((dx * dx + dy * dy).squareRoot(), 0.001)
        let ux = dx / len, uy = dy / len
        let nx = -uy, ny = ux
        let headLen = min(headLength(w), len * 0.7)
        let headHalf = min(headHalfWidth(w), max(headLen * 0.75, w))
        let tailHalf = max(w * 0.18, 0.75)
        let neckHalf = max(w * 0.55, 1.2)
        let neck = CGPoint(x: b.x - ux * headLen, y: b.y - uy * headLen)
        func pt(_ base: CGPoint, _ side: CGFloat) -> CGPoint { CGPoint(x: base.x + nx * side, y: base.y + ny * side) }
        let path = NSBezierPath()
        path.move(to: pt(a, tailHalf))
        path.line(to: pt(neck, neckHalf))
        path.line(to: pt(neck, headHalf))
        path.line(to: b)
        path.line(to: pt(neck, -headHalf))
        path.line(to: pt(neck, -neckHalf))
        path.line(to: pt(a, -tailHalf))
        path.close()
        path.lineJoinStyle = .round
        return path
    }
}

enum Highlighter {
    static func width(_ w: CGFloat) -> CGFloat { w * 3 + 8 }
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

/// 흰 테두리와 그림자. 모든 주석이 같은 느낌을 갖게 한다.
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

extension Annotation {
    /// 뒤집힌(왼쪽 위 원점) 현재 그래픽 문맥에 이미지 픽셀 좌표로 그린다.
    /// - pixelScale: 1포인트당 픽셀 수(레티나 캡처는 2). 그림자·테두리 굵기에 쓴다.
    func draw(pixelated: NSImage?, imageSize: CGSize, pixelScale: CGFloat) {
        let outline = max(1.5 * pixelScale, width * 0.3)
        switch shape {
        case let .arrow(a, b):
            let path = Arrow.path(from: a, to: b, width: width)
            withShadow(pixelScale) {
                NSColor.white.setStroke()
                path.lineWidth = outline * 2
                path.stroke()
            }
            color.setFill()
            path.fill()

        case let .line(a, b):
            let path = NSBezierPath()
            path.move(to: a); path.line(to: b)
            strokeWithOutline(path, outline: outline, scale: pixelScale)

        case let .rectangle(r):
            strokeWithOutline(NSBezierPath(rect: r.standardized), outline: outline, scale: pixelScale)

        case let .roundedRectangle(r):
            let r = r.standardized
            let radius = min(min(r.width, r.height) * 0.25, 14 * pixelScale + width)
            strokeWithOutline(NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius), outline: outline, scale: pixelScale)

        case let .ellipse(r):
            strokeWithOutline(NSBezierPath(ovalIn: r.standardized), outline: outline, scale: pixelScale)

        case let .marker(pts):
            let path = NSBezierPath.smooth(pts)
            path.lineWidth = width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            withShadow(pixelScale * 0.5) {
                color.setStroke()
                path.stroke()
            }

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

    private func strokeWithOutline(_ path: NSBezierPath, outline: CGFloat, scale: CGFloat) {
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        withShadow(scale) {
            NSColor.white.setStroke()
            path.lineWidth = width + outline * 2
            path.stroke()
        }
        color.setStroke()
        path.lineWidth = width
        path.stroke()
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
        case let (.stamp(k, c, r, tip), .stampTail):
            let len = tip.map { max($0.distance(to: c), r * EditStyle.minTailFactor) } ?? r * EditStyle.defaultTailFactor
            let a = atan2(p.y - c.y, p.x - c.x)
            copy.shape = .stamp(k, c, r, CGPoint(x: c.x + cos(a) * len, y: c.y + sin(a) * len))
        default:
            break
        }
        return copy
    }

    /// 고른 주석 위에 겹쳐 그리는 파란 선의 모양(이미지 픽셀).
    var selectionPath: NSBezierPath? {
        switch shape {
        case let .arrow(a, b), let .line(a, b):
            let path = NSBezierPath(); path.move(to: a); path.line(to: b); return path
        case let .rectangle(r), let .pixelate(r): return NSBezierPath(rect: r.standardized)
        case let .roundedRectangle(r):
            let r = r.standardized, rad = min(r.width, r.height) * 0.15
            return NSBezierPath(roundedRect: r, xRadius: rad, yRadius: rad)
        case let .ellipse(r): return NSBezierPath(ovalIn: r.standardized)
        case let .marker(pts), let .highlighter(pts): return NSBezierPath.smooth(pts)
        case let .stamp(_, c, r, _):
            let rr = r * EditStyle.ringFactor
            return NSBezierPath(ovalIn: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2))
        case .text: return nil
        }
    }
}

/// 손잡이 계산.
enum EditStyle {
    /// 도형은 네 모서리만(Skitch 와 같이 변 손잡이 없음).
    static let boxHandles: [CropHandle] = CropHandle.allCases.filter { $0.isCorner }
    static let minScale: CGFloat = 0.1
    /// 스탬프 둘레 원 반지름(스탬프 반지름의 배수, Skitch 80pt / 32pt).
    static let ringFactor: CGFloat = 2.5
    /// 꼬리가 없던 스탬프에 새로 붙이는 꼬리 길이(반지름 배수).
    static let defaultTailFactor: CGFloat = 1.5
    static let minTailFactor: CGFloat = 1.2
    /// 꼬리 없는 스탬프의 둘레 점 방향(오른쪽 아래 45도).
    static let defaultTailAngle: CGFloat = .pi / 4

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
