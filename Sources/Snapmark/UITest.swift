import AppKit
import CoreImage.CIFilterBuiltins
import Carbon.HIToolbox

/// --ui-test <이미지> <결과 폴더>
/// 실제 편집 창을 띄우고 도구 열·하위 열·아래 막대 버튼을 눌러 보고, 캔버스에는 NSEvent 를 보내 마우스·키 조작을 재현한다.
/// 단계마다 창을 캡처하고, 결과를 검사해 통과/실패를 출력한다.
final class UITestRunner {
    let imageURL: URL
    let outDir: URL
    weak var app: AppDelegate?
    private var editor: EditorWindowController!
    private var failures: [String] = []
    private var passes = 0
    private var step = 0

    init(image: String, outDir: String, app: AppDelegate) {
        imageURL = URL(fileURLWithPath: image)
        self.outDir = URL(fileURLWithPath: outDir, isDirectory: true)
        self.app = app
    }

    private var canvas: CanvasView { editor.canvas }
    private var window: NSWindow { editor.window! }
    private var column: ToolColumnView { editor.column }

    func start() {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        guard let app, let (cg, scale) = Renderer.load(url: imageURL) else { finish("이미지를 열지 못함"); return }
        editor = app.openEditor(image: cg, pixelScale: scale, title: "ui-test")
        window.setFrame(NSRect(origin: NSPoint(x: 110, y: 120), size: WindowLayout.defaultSize), display: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.run() }
    }

    // MARK: 이벤트 보내기 (이미지 비율 좌표 → 창 좌표)

    private func windowPoint(_ fx: CGFloat, _ fy: CGFloat) -> NSPoint {
        let px = CGPoint(x: canvas.imagePixelSize.width * fx, y: canvas.imagePixelSize.height * fy)
        return canvas.convert(canvas.toView(px), to: nil)
    }

    private func mouse(_ type: NSEvent.EventType, _ p: NSPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) {
        let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        window.sendEvent(e)
    }

    private func drag(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat), flags: NSEvent.ModifierFlags = []) {
        let p1 = windowPoint(a.0, a.1), p2 = windowPoint(b.0, b.1)
        mouse(.leftMouseDown, p1, flags: flags)
        for i in 1...12 {
            let t = CGFloat(i) / 12
            mouse(.leftMouseDragged, NSPoint(x: p1.x + (p2.x - p1.x) * t, y: p1.y + (p2.y - p1.y) * t), flags: flags)
        }
        mouse(.leftMouseUp, p2, flags: flags)
    }

    private func click(_ a: (CGFloat, CGFloat), clicks: Int = 1) {
        let p = windowPoint(a.0, a.1)
        mouse(.leftMouseDown, p, clicks: clicks)
        mouse(.leftMouseUp, p, clicks: clicks)
    }

    private func key(_ chars: String, code: UInt16, flags: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: chars,
                                     charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            if type == .keyDown, flags.contains(.command) {
                if window.isKeyWindow {
                    if NSApp.mainMenu?.performKeyEquivalent(with: e) == true { continue }
                } else if let item = menuItem(chars: chars, flags: flags), let action = item.action {
                    // 다른 앱이 앞에 있어 키 창이 아니면, 같은 메뉴 항목의 명령을 창의 응답자 사슬로 보낸다.
                    if editor.validateMenuItem(item) { _ = window.firstResponder?.tryToPerform(action, with: item) }
                    continue
                }
            }
            window.sendEvent(e)
        }
    }

    private func menuItem(chars: String, flags: NSEvent.ModifierFlags) -> NSMenuItem? {
        let wanted = flags.intersection([.command, .shift, .option, .control])
        func search(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if let sub = item.submenu, let found = search(sub) { return found }
                var mask = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
                if item.keyEquivalent != item.keyEquivalent.lowercased() { mask.insert(.shift) }
                if !item.keyEquivalent.isEmpty, item.keyEquivalent.lowercased() == chars.lowercased(), mask == wanted { return item }
            }
            return nil
        }
        return NSApp.mainMenu.flatMap(search)
    }

    /// 메뉴 제목으로 항목을 찾아 그 명령을 응답자 사슬로 보낸다(메뉴를 고른 것과 같다).
    private func menu(_ path: String...) {
        var menu = NSApp.mainMenu
        var found: NSMenuItem?
        for title in path {
            found = menu?.items.first { $0.title == title }
            menu = found?.submenu
        }
        guard let item = found, let action = item.action else { expect(false, "메뉴 \(path.joined(separator: " > ")) 없음"); return }
        if let target = item.target { _ = (target as AnyObject).perform(action, with: item); return }
        let responder = window.firstResponder ?? window
        if !responder.tryToPerform(action, with: item) { expect(false, "메뉴 \(path.joined(separator: " > ")) 명령 실패") }
    }

    /// 도구 열 버튼으로 도구를 고른다. 묶음 안의 도구는 하위 열을 열어 고른다.
    private func tool(_ t: ToolKind) {
        guard t != .select else { editor.select(tool: .select); return }
        let g = t.group
        guard let b = column.groupButtons[g] else { expect(false, "\(g) 버튼 없음"); return }
        b.performClick(nil)
        if canvas.tool != t {
            if column.openSub == nil { b.performClick(nil) } // 이미 고른 묶음을 다시 누르면 하위 열
            guard let sub = column.subButton(matching: t.label) else { expect(false, "하위 열에 \(t.label) 없음"); return }
            sub.performClick(nil)
        }
        if canvas.tool != t { expect(false, "도구 \(t.label) 고르기") }
        window.makeFirstResponder(canvas)
    }

    private func stamp(_ k: StampKind) {
        guard let b = column.groupButtons[.stamp] else { return }
        if canvas.tool.group != .stamp { b.performClick(nil) }
        if column.openSub == nil { b.performClick(nil) }
        column.subButton(matching: k.label)?.performClick(nil)
        window.makeFirstResponder(canvas)
    }

    private func expect(_ ok: Bool, _ what: String) {
        print(ok ? "  ✓ \(what)" : "  ✗ \(what)")
        if ok { passes += 1 } else { failures.append(what) }
    }

    private func snapshot(_ name: String) {
        step += 1
        window.displayIfNeeded()
        let url = outDir.appendingPathComponent(String(format: "%02d-%@.png", step, name))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
        try? p.run()
        p.waitUntilExit()
        print("  📷 \(url.lastPathComponent)")
    }

    /// 스냅샷을 찍고, 고른 주석 둘레(창 왼쪽 위 기준 포인트)를 함께 출력한다. 비교 그림을 자를 때 쓴다.
    private func snapshotSelection(_ name: String) {
        snapshot(name)
        guard let a = canvas.selectedAnnotation else { return }
        var r = CGRect(p1: canvas.toView(a.bounds.origin), p2: canvas.toView(CGPoint(x: a.bounds.maxX, y: a.bounds.maxY)))
        for (_, p) in canvas.editHandlePoints() { r = r.union(CGRect(origin: p, size: .zero)) }
        if let path = a.selectionPath(pixelScale: canvas.pixelScale) { let b = path.bounds; r = r.union(CGRect(p1: canvas.toView(b.origin), p2: canvas.toView(CGPoint(x: b.maxX, y: b.maxY)))) }
        let w = frameInWindow(canvas)
        let crop = r.insetBy(dx: -40, dy: -40).offsetBy(dx: w.minX, dy: w.minY)
        print("     자르기 \(Int(crop.minX)) \(Int(crop.minY)) \(Int(crop.width)) \(Int(crop.height))")
    }

    /// 회색 바탕에 주석 하나를 그려 픽셀을 본다(Skitch 2.9 캡처를 잰 값과 비교).
    /// 가로·세로 색 띠 그림(빨강은 가로, 초록은 세로로 바뀌어 칸마다 평균 색이 다르다).
    static func gradientImage(width: Int, height: Int) -> CGImage? {
        var px = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                px[i] = UInt8((x * 5) % 256); px[i + 1] = UInt8((y * 7) % 256); px[i + 2] = 80
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static func makeImage(_ px: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// 예전 방식: CIPixellate(칸 가운데 한 점 색). 비교용.
    static func ciPixellate(_ img: CGImage, block: CGFloat, alignTop: Bool) -> CGImage? {
        let f = CIFilter.pixellate()
        f.inputImage = CIImage(cgImage: img).clampedToExtent()
        f.scale = Float(block)
        f.center = alignTop ? CGPoint(x: 0, y: CGFloat(img.height)) : .zero
        let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        return f.outputImage.flatMap { CIContext(options: [.workingColorSpace: Renderer.colorSpace]).createCGImage($0, from: r, format: .RGBA8, colorSpace: Renderer.colorSpace) }
    }

    /// 가짜 터미널 화면: 어두운 바탕에 밝은 고정폭 글자.
    static func terminalImage(width: Int, height: Int) -> CGImage? {
        guard let ctx = Renderer.makeContext(width: width, height: height) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let font = NSFont.monospacedSystemFont(ofSize: 26, weight: .regular)
        let lines = ["$ swift build -c release", "Compiling Snapmark Renderer.swift", "Build complete! (12.34s)",
                     "$ ls -la Sources/Snapmark", "total 1024 drwxr-xr-x  14 user", "-rw-r--r--  Annotation.swift 4821"]
        for (i, l) in lines.enumerated() {
            NSAttributedString(string: l, attributes: [.font: font, .foregroundColor: NSColor(white: 0.92, alpha: 1)])
                .draw(at: CGPoint(x: 12, y: CGFloat(height) - 44 - CGFloat(i) * 44))
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// 칸 하나하나의 밝기(0~255, 칸 왼쪽 위 모서리 다음 픽셀) 평균·표준편차·최대.
    static func blockStats(_ img: CGImage, block: Int) -> (mean: Int, sd: Int, max: Int) {
        let rep = NSBitmapImageRep(cgImage: img)
        var v: [Double] = []
        for by in stride(from: 0, to: img.height - block, by: block) {
            for bx in stride(from: 0, to: img.width - block, by: block) {
                guard let c = rep.colorAt(x: bx + block / 2, y: by + block / 2)?.usingColorSpace(.sRGB) else { continue }
                v.append((0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent) * 255)
            }
        }
        guard !v.isEmpty else { return (0, 0, 0) }
        let m = v.reduce(0, +) / Double(v.count)
        let sd = (v.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(v.count)).squareRoot()
        return (Int(m.rounded()), Int(sd.rounded()), Int(v.max()!.rounded()))
    }

    /// 모자이크 그림에서 왼쪽 위부터 가로·세로로 색이 바뀌는 자리(픽셀, 위가 0).
    static func mosaicEdges(_ img: CGImage, row: Int, col: Int, limit: Int) -> (x: [Int], y: [Int]) {
        let rep = NSBitmapImageRep(cgImage: img)
        func key(_ x: Int, _ y: Int) -> [Int] {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [] }
            return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        var xs: [Int] = [], ys: [Int] = []
        for x in 1..<min(limit, img.width) where key(x, row) != key(x - 1, row) { xs.append(x) }
        for y in 1..<min(limit, img.height) where key(col, y) != key(col, y - 1) { ys.append(y) }
        return (xs, ys)
    }

    private func mosaicChecks() {
        // 비교 그림용: 가짜 그림(시험 그림)의 같은 자리를 예전 방식(긴 변/70 px)과 새 방식으로 저장
        let base = canvas.state.base, ps = canvas.pixelScale
        let crop = CGRect(x: base.width / 3, y: base.height / 3, width: Int(240 * ps), height: Int(160 * ps))
        func save(_ img: CGImage?, _ name: String) {
            guard let img, let c = img.cropping(to: crop),
                  let d = NSBitmapImageRep(cgImage: c).representation(using: .png, properties: [:]) else { return }
            try? d.write(to: outDir.appendingPathComponent(name))
        }
        save(base, "mosaic-original.png")
        save(Self.ciPixellate(base, block: max(10, CGFloat(max(base.width, base.height)) / 70), alignTop: false), "mosaic-old.png")
        save(Renderer.pixelated(base, pixelScale: ps), "mosaic-new.png")

        // 가짜 터미널 글자 그림: 원본 / 예전(CIPixellate, 칸 가운데 한 점) / 새(칸 평균)
        if let term = Self.terminalImage(width: 720, height: 300) {
            let blk = MosaicStyle.blockPixels(pixelScale: 2)
            let center = Self.ciPixellate(term, block: blk, alignTop: true)
            var t0 = Date()
            let avg = Renderer.pixelated(term, pixelScale: 2)
            _ = t0
            for (img, name) in [(Optional(term), "mosaic-term-original.png"), (center, "mosaic-term-center.png"), (avg, "mosaic-term-avg.png")] {
                if let img, let d = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                    try? d.write(to: outDir.appendingPathComponent(name))
                }
            }
            if let c = center, let a = avg {
                let sc = Self.blockStats(c, block: Int(blk)), sa = Self.blockStats(a, block: Int(blk))
                print("     가짜 글자 칸 밝기: 가운데 점 평균 \(sc.mean) 표준편차 \(sc.sd) 최대 \(sc.max) / 칸 평균 평균 \(sa.mean) 표준편차 \(sa.sd) 최대 \(sa.max)")
                expect(sa.sd < sc.sd && sa.max < sc.max, "칸 평균은 가운데 점보다 칸 밝기 표준편차·최대가 작다")
            }
            // 큰 그림 걸리는 시간
            for (w, h) in [(3024, 1964), (6048, 3928)] {
                if let big = Self.gradientImage(width: w, height: h) {
                    t0 = Date()
                    _ = Renderer.pixelated(big, pixelScale: 2)
                    print("     모자이크 시간 \(w)×\(h): \(Int(Date().timeIntervalSince(t0) * 1000))ms")
                }
            }
        }

        // 가는 흰 선 하나가 든 칸: 평균은 바탕과 흰색 사이, CIPixellate 는 가운데 한 점
        do {
            let b = Int(MosaicStyle.blockPixels(pixelScale: 1)), side = b * 4
            var px = [UInt8](repeating: 0, count: side * side * 4)
            for y in 0..<side { for x in 0..<side { let i = (y * side + x) * 4
                let white = x == b + b / 2   // 둘째 칸 가운데 세로 1px 흰 선
                px[i] = white ? 255 : 20; px[i + 1] = white ? 255 : 20; px[i + 2] = white ? 255 : 20; px[i + 3] = 255 } }
            let img = Self.makeImage(px, width: side, height: side)
            if let img, let a = Renderer.pixelated(img, pixelScale: 1), let c = Self.ciPixellate(img, block: CGFloat(b), alignTop: true) {
                let ra = NSBitmapImageRep(cgImage: a), rc = NSBitmapImageRep(cgImage: c)
                // 색 관리 변환 없이 바이트 그대로 읽는다
                func lum(_ r: NSBitmapImageRep, _ x: Int, _ y: Int) -> Int {
                    guard let d = r.bitmapData else { return -1 }
                    return Int(d[y * r.bytesPerRow + x * (r.bitsPerPixel / 8)])
                }
                let want = (255 + 20 * (b - 1) + b / 2) / b
                let va = lum(ra, b + 1, 1), vc = lum(rc, b + 1, 1)
                print("     가는 흰 선 칸: 칸 평균 \(va) (기대 \(want)), CIPixellate \(vc), 바탕 20")
                expect(abs(va - want) <= 1, "가는 흰 선이 든 칸은 평균색(\(want))")
                expect(lum(ra, b, b - 1) == va && lum(ra, 2 * b - 1, 0) == va, "평균 칸 안은 한 색")
                expect(vc == 255 || vc == 20, "CIPixellate 는 칸 가운데 한 점 색(\(vc))을 쓴다 — 원인 확인")
                expect(lum(ra, 0, 0) == 20, "흰 선 없는 칸은 바탕색 그대로")
            } else { expect(false, "가는 흰 선 그림 만들기") }
        }
        // 그림 크기 둘 × 배율 둘: 칸 크기(pt)가 늘 같아야 한다
        for (w, h) in [(900, 600), (3024, 1964)] {
            for ps in [CGFloat(1), 2] {
                guard let img = Self.gradientImage(width: w, height: h), let pix = Renderer.pixelated(img, pixelScale: ps) else {
                    expect(false, "모자이크 그림 만들기 \(w)×\(h)"); continue
                }
                let b = Int(MosaicStyle.blockPixels(pixelScale: ps))
                let e = Self.mosaicEdges(pix, row: 3, col: 3, limit: b * 6 + 2)
                let wantX = (1...6).map { $0 * b }, wantY = (1...6).map { $0 * b }
                expect(e.x == wantX && e.y == wantY,
                       "\(w)×\(h) 배율 \(Int(ps)): 칸 \(b)px = \(MosaicStyle.blockPoints)pt, 격자는 그림 왼쪽 위 기준 (가로 \(e.x.prefix(3)) 세로 \(e.y.prefix(3)))")
                // 칸 안은 한 색(흐림 번짐 없음)
                let rep = NSBitmapImageRep(cgImage: pix)
                let c1 = rep.colorAt(x: b + 1, y: b + 1), c2 = rep.colorAt(x: 2 * b - 2, y: 2 * b - 2)
                expect(c1 == c2, "\(w)×\(h) 배율 \(Int(ps)): 칸 안은 한 색")
            }
        }
    }

    private func styleChecks(ps: CGFloat) {
        let size = 400
        func render(_ a: Annotation, shadow: Bool = true) -> NSBitmapImageRep {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            let ctx = NSGraphicsContext(bitmapImageRep: rep)!
            NSGraphicsContext.current = ctx
            NSColor(white: 0.5, alpha: 1).setFill()
            CGRect(x: 0, y: 0, width: size, height: size).fill()
            ctx.cgContext.translateBy(x: 0, y: CGFloat(size))
            ctx.cgContext.scaleBy(x: 1, y: -1)
            a.draw(pixelated: nil, imageSize: CGSize(width: size, height: size), pixelScale: 2, shadow: shadow)
            NSGraphicsContext.restoreGraphicsState()
            return rep
        }
        // 뒤집힌 좌표(위가 0)의 점 밝기
        func lum(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> CGFloat {
            let c = rep.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
            return (c.redComponent + c.greenComponent + c.blueComponent) / 3
        }
        let red = Palette.colors[0], w = Palette.strokeWidths[Palette.defaultSizeIndex] * 2
        // 사각형·선·타원·마커: 선 바로 바깥이 바탕 그대로(흰 테두리·그림자 없음)
        let rect = render(Annotation(shape: .rectangle(CGRect(x: 100, y: 100, width: 200, height: 150)), color: red, width: w))
        let outside = Int(250 + w / 2 + 3)
        expect(abs(lum(rect, 200, outside) - 0.5) < 0.02 && abs(lum(rect, 200, Int(100 - w / 2 - 3)) - 0.5) < 0.02,
               "사각형: 흰 테두리·그림자 없음 (바깥 밝기 \(String(format: "%.2f", lum(rect, 200, outside))))")
        let ell = render(Annotation(shape: .ellipse(CGRect(x: 100, y: 100, width: 200, height: 150)), color: red, width: w))
        expect(abs(lum(ell, 200, outside) - 0.5) < 0.02, "타원: 흰 테두리 없음")
        let line = render(Annotation(shape: .line(CGPoint(x: 80, y: 200), CGPoint(x: 320, y: 200)), color: red, width: w))
        expect(abs(lum(line, 200, outside - 50) - 0.5) < 0.02, "선: 흰 테두리 없음")
        let mk = render(Annotation(shape: .marker([CGPoint(x: 80, y: 200), CGPoint(x: 200, y: 200), CGPoint(x: 320, y: 200)]), color: red, width: w))
        expect(abs(lum(mk, 200, Int(200 + w / 2 + 3)) - 0.5) < 0.02, "마커: 흰 테두리·그림자 없음")
        // 화살표: 흰 테두리 없이 아래쪽에만 그림자
        let arrowShape = Shape.arrow(CGPoint(x: 60, y: 200), CGPoint(x: 340, y: 200))
        let ar = render(Annotation(shape: arrowShape, color: red, width: w))
        let arPath = Arrow.path(from: CGPoint(x: 60, y: 200), to: CGPoint(x: 340, y: 200), width: w)
        var half: CGFloat = 0
        while arPath.contains(CGPoint(x: 150, y: 200 + half + 0.25)) && half < 100 { half += 0.25 }
        let below = lum(ar, 150, Int(200 + half + 3)), above = lum(ar, 150, Int(200 - half - 4))
        expect(below < 0.47 && above > 0.48, "화살표: 흰 테두리 없음, 아래로 그림자 (위 \(String(format: "%.2f", above)), 아래 \(String(format: "%.2f", below)))")
        let arPlain = render(Annotation(shape: arrowShape, color: red, width: w), shadow: false)
        expect(abs(lum(arPlain, 150, Int(200 + half + 3)) - 0.5) < 0.02, "고른 화살표는 그림자 없이 그림(Skitch 와 같음)")
        // 스탬프 꼬리: 띠 반폭 0.575R, 끝 0.45R 만 뾰족
        let r: CGFloat = 50, c = CGPoint(x: 150, y: 150), tip = CGPoint(x: 150 + 130, y: 150)
        if let tail = StampArt.tailPath(center: c, radius: r, tip: tip) {
            let ringR = r * StampTail.ringFactor, hw = ringR * StampTail.halfWidthFactor
            let shoulder = 130 - ringR * StampTail.pointFactor
            expect(tail.contains(CGPoint(x: c.x + shoulder - 2, y: c.y + hw - 1)) && !tail.contains(CGPoint(x: c.x + shoulder - 2, y: c.y + hw + 2)),
                   "스탬프 꼬리: 두툼한 띠(반폭 \(Int(hw))px = 0.575R)")
            expect(tail.contains(CGPoint(x: tip.x - 2, y: tip.y)) && !tail.contains(CGPoint(x: tip.x - 10, y: tip.y + hw * 0.6)),
                   "스탬프 꼬리: 끝이 뾰족한 오각형")
            expect(abs(tail.bounds.height - hw * 2) < 1, "스탬프 꼬리 폭이 길이와 상관없이 같음")
        } else { expect(false, "스탬프 꼬리 있음") }
        // 화살표: 꼬리는 가늘고 머리 쪽으로 점점 굵어지는 쐐기, 머리 크기는 길이와 상관없이 같음(Skitch 보통 크기 값)
        let w3: CGFloat = 3
        func halfWidth(_ path: NSBezierPath, atX x: CGFloat) -> CGFloat {
            var h: CGFloat = 0
            while path.contains(CGPoint(x: x, y: 200 + h + 0.25)) && h < 200 { h += 0.25 }
            return h
        }
        let long = Arrow.path(from: CGPoint(x: 0, y: 200), to: CGPoint(x: 600, y: 200), width: w3)
        let shaft = 600 - Arrow.headLength(w3)
        let hTail = halfWidth(long, atX: 2), hMid = halfWidth(long, atX: shaft * 0.5), hNeck = halfWidth(long, atX: shaft - 1)
        expect(hTail < 2 && hMid > hTail * 1.8 && hNeck > hMid * 1.8 && abs(hNeck - w3 * Arrow.neckHalfFactor) < 0.5,
               "화살표 몸통이 쐐기 모양 (반폭 꼬리 \(String(format: "%.1f", hTail)) → 가운데 \(String(format: "%.1f", hMid)) → 목 \(String(format: "%.1f", hNeck)))")
        let short = Arrow.path(from: CGPoint(x: 0, y: 200), to: CGPoint(x: 300, y: 200), width: w3)
        expect(abs(long.bounds.height - short.bounds.height) < 0.5 && abs(long.bounds.height - Arrow.headHalfWidth(w3) * 2) < 0.5,
               "화살표 머리 폭이 길이와 상관없이 같음 (\(Int(long.bounds.height))pt, Skitch 37.5pt)")
        expect(Palette.strokeWidths[Palette.defaultSizeIndex] == 3 && Palette.fontSizes[Palette.defaultSizeIndex] == 28
               && zip(Palette.strokeWidths, Palette.strokeWidths.dropFirst()).allSatisfy { $0 < $1 }, "크기 단계: 보통 선 3pt·글자 28pt, 점점 커짐")
        _ = ps
    }

    /// 창 왼쪽 위 기준 좌표(위가 0).
    private func frameInWindow(_ v: NSView) -> CGRect {
        let r = v.convert(v.bounds, to: nil)
        return CGRect(x: r.minX, y: window.frame.height - r.maxY, width: r.width, height: r.height)
    }

    private func count() -> Int { canvas.state.annotations.count }

    private func pump(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: 시나리오

    /// 이 환경 변수가 있으면 앞으로 나오지 않는다(사용자가 다른 앱을 쓰는 중에 시험할 때).
    static let backgroundEnvKey = "SNAPMARK_UITEST_BACKGROUND"

    private func run() {
        window.makeKeyAndOrderFront(nil)
        if ProcessInfo.processInfo.environment[Self.backgroundEnvKey] == nil { NSApp.activate(ignoringOtherApps: true) }
        window.makeFirstResponder(canvas)
        window.layoutIfNeeded()
        let pixelW = canvas.imagePixelSize.width, pixelH = canvas.imagePixelSize.height

        print("0. 창 배치 (Skitch 치수)")
        let H = window.frame.height
        expect(window.frame.size == WindowLayout.defaultSize, "창 크기 1292×774 (\(window.frame.size))")
        expect(frameInWindow(editor.topBar).height == WindowLayout.topChrome, "제목 줄+위 막대 70")
        expect(frameInWindow(editor.bottomBar).height == WindowLayout.bottomBarHeight && frameInWindow(editor.bottomBar).maxY == H, "아래 막대 32")
        expect(frameInWindow(column).width == ColumnLayout.width, "도구 열 폭 57")
        let arrowF = frameInWindow(column.groupButtons[.arrow]!)
        let textF = frameInWindow(column.groupButtons[.text]!)
        let sizeF = frameInWindow(column.sizeButton)
        expect(arrowF.size == CGSize(width: 42, height: 42) && arrowF.minX == 6, "도구 버튼 42×42, x=6 (\(arrowF))")
        expect(textF.minY - arrowF.minY == 40, "도구 간격 40")
        expect(abs((arrowF.minY + sizeF.maxY) / 2 - H / 2) <= 1, "도구 묶음이 창 세로 가운데 (위 \(arrowF.minY), 아래 \(sizeF.maxY))")
        expect(frameInWindow(column.colorButton).minY - arrowF.minY == ColumnLayout.colorY, "색 버튼 위치(구분선 아래, \(Int(ColumnLayout.colorY)))")
        let scrollF = frameInWindow(editor.scrollView)
        expect(scrollF.minX == 57 && scrollF.minY == 70 && scrollF.width == 1234 && scrollF.height == 672, "캔버스 영역 \(scrollF)")
        let tb = editor.topBar
        let capF = frameInWindow(tb.captureButton), menuF = frameInWindow(tb.captureMenuButton)
        expect(capF.size == CGSize(width: 85, height: 23) && menuF.size == CGSize(width: 28, height: 28), "화면 캡처 85×23 + ▾ 28×28")
        expect(abs((capF.minX + menuF.maxX) / 2 - window.frame.width / 2) <= 1, "화면 캡처 버튼 가로 가운데")
        expect(frameInWindow(tb.trashButton).maxX == window.frame.width - 2 && frameInWindow(tb.shareButton).width == 24, "공유·휴지통 오른쪽 끝")
        expect(editor.dragTab.parent === window, "끌어내기 탭이 붙은 창")
        let tabF = editor.dragTab.frame
        expect(tabF.size == BottomBarLayout.dragTabSize && abs(tabF.midX - window.frame.midX) <= 1
               && tabF.maxY == window.frame.minY + 31, "끌어내기 탭 158×44, 가운데, 막대 위 1pt 아래 (\(tabF))")
        for (g, b) in column.groupButtons { expect(b.toolTip == g.help, "도움말 \(g.help)") }
        expect(canvas.expandButtons.values.allSatisfy { $0.toolTip == AXHelp.expand }, "확장 버튼 도움말")
        snapshot("normal")

        print("1. 도형 그리기 (도구 열·하위 열)")
        tool(.rectangle); drag((0.10, 0.10), (0.35, 0.30))
        expect(count() == 1, "직사각형 1개")
        expect(column.openSub == nil, "하위 열을 고르면 닫힘(압정 꺼짐)")
        tool(.roundedRectangle); drag((0.40, 0.10), (0.60, 0.25))
        expect(column.groupButtons[.shape] != nil && column.displayedTool(for: .shape) == .roundedRectangle, "도형 버튼 아이콘이 고른 하위 도구로 바뀜")
        tool(.ellipse); drag((0.65, 0.10), (0.90, 0.30))
        tool(.line); drag((0.10, 0.40), (0.40, 0.40), flags: .shift)
        tool(.arrow); drag((0.70, 0.70), (0.50, 0.45))
        expect(count() == 5, "도형 5개")
        if case let .arrow(a, b)? = canvas.state.annotations.last?.shape {
            expect(a.x > b.x && a.y > b.y, "화살표 방향(끝점이 왼쪽 위)")
        } else { expect(false, "마지막이 화살표") }

        print("1-1. 하위 열 열기·압정")
        column.groupButtons[.shape]!.performClick(nil) // 도형을 고르고
        column.groupButtons[.shape]!.performClick(nil) // 다시 누르면 하위 열
        pump(0.3)
        expect(column.openSub == .group(.shape), "도형 하위 열 열림")
        expect(!column.pinButton.isHidden && column.pinButton.toolTip == AXHelp.pin, "압정 버튼")
        let subRect = column.subButton(matching: ToolKind.rectangle.label).map { frameInWindow($0) }
        expect(subRect?.minY == frameInWindow(column.groupButtons[.shape]!).minY, "도형 하위 항목이 도형 버튼 줄부터")
        expect(subRect?.minX == ColumnLayout.subColumnX - ColumnLayout.slideDistance, "하위 열이 밀려 들어옴 x=\(subRect?.minX ?? -1)")
        snapshot("shape-subcolumn")
        column.pinButton.performClick(nil)
        column.subButton(matching: ToolKind.ellipse.label)?.performClick(nil)
        expect(column.openSub == .group(.shape) && canvas.tool == .ellipse, "압정이면 고른 뒤에도 하위 열 유지")
        column.pinButton.performClick(nil)
        key("\u{1b}", code: 53)
        pump(0.3)
        expect(column.openSub == nil, "Esc 로 하위 열 닫힘")

        print("1-2. 모자이크는 도구 열 단추(스탬프와 자르기 사이)")
        expect(ToolGroup.allCases == [.arrow, .text, .shape, .pen, .stamp, .pixelate, .crop], "도구 열 순서: 화살표·글자·도형·펜·스탬프·모자이크·자르기")
        expect(!ToolGroup.pixelate.isGrouped && !ToolGroup.stamp.subItems.contains(.tool(.pixelate)), "모자이크는 하위 열이 없고 스탬프 하위 열에서 빠짐")
        let savedFrame = window.frame
        for (label, size) in [("기본 창", WindowLayout.defaultSize), ("가장 작은 창", WindowLayout.minSize)] {
            window.setFrame(NSRect(origin: savedFrame.origin, size: size), display: true)
            pump(0.2)
            let colFrame = frameInWindow(column)
            let mf = frameInWindow(column.groupButtons[.pixelate]!)
            let sf = frameInWindow(column.groupButtons[.stamp]!), cf = frameInWindow(column.groupButtons[.crop]!)
            expect(colFrame.contains(mf) && mf.minY > sf.minY && mf.minY < cf.minY,
                   "\(label): 모자이크 단추가 스탬프와 자르기 사이에 보임 (\(Int(mf.minY))~\(Int(mf.maxY)) / 열 \(Int(colFrame.minY))~\(Int(colFrame.maxY)))")
            expect(frameInWindow(column.groupButtons[.arrow]!).minY >= colFrame.minY && frameInWindow(column.sizeButton).maxY <= colFrame.maxY,
                   "\(label): 도구·색·굵기 단추가 잘리지 않음")
            column.groupButtons[.pixelate]!.performClick(nil)
            pump(0.2)
            expect(canvas.tool == .pixelate && column.openSub == nil, "\(label): 모자이크 단추를 누르면 바로 모자이크 도구(하위 열 없음)")
            column.groupButtons[.pixelate]!.performClick(nil)
            expect(column.openSub == nil, "\(label): 다시 눌러도 하위 열이 열리지 않음")
            snapshot(size == WindowLayout.defaultSize ? "column-mosaic" : "column-mosaic-small")
            column.groupButtons[.stamp]!.performClick(nil)
            column.groupButtons[.stamp]!.performClick(nil)
            pump(0.3)
            expect(column.subButtons.count == StampKind.allCases.count && column.subButton(matching: ToolKind.pixelate.label) == nil, "\(label): 스탬프 하위 열은 스탬프 5개만")
            if size == WindowLayout.minSize {
                let pinF = frameInWindow(column.pinButton)
                expect(pinF.minY >= colFrame.minY && column.subButtons.allSatisfy { colFrame.contains(frameInWindow($0)) }, "\(label): 스탬프 하위 열·압정이 잘리지 않음")
            }
            key("\u{1b}", code: 53)
            pump(0.3)
        }
        window.setFrame(savedFrame, display: true)
        pump(0.2)
        tool(.arrow)

        print("1-3. 하위 열 바깥을 누르면 닫힘")
        let n13 = count()
        column.groupButtons[.shape]!.performClick(nil)
        column.groupButtons[.shape]!.performClick(nil)
        pump(0.3)
        let toolBefore = canvas.tool
        expect(column.openSub == .group(.shape), "도형 하위 열 열림")
        drag((0.06, 0.10), (0.14, 0.18))
        pump(0.3)
        expect(column.openSub == nil && count() == n13 && canvas.tool == toolBefore, "캔버스를 누르면 하위 열만 닫히고 그려지지 않음")
        drag((0.06, 0.10), (0.14, 0.18))
        expect(count() == n13 + 1, "닫힌 뒤에는 캔버스에 그려짐")
        key("z", code: 6, flags: .command)
        column.groupButtons[.shape]!.performClick(nil)
        column.groupButtons[.shape]!.performClick(nil)
        pump(0.3)
        let colBottom = column.convert(NSPoint(x: column.bounds.midX, y: column.bounds.maxY - 6), to: nil)
        mouse(.leftMouseDown, colBottom); mouse(.leftMouseUp, colBottom)
        pump(0.3)
        expect(column.openSub == nil && canvas.tool == toolBefore, "도구 열 빈 곳을 누르면 하위 열만 닫힘")
        column.sizeButton.performClick(nil)
        pump(0.3)
        key("\u{1b}", code: 53)
        pump(0.3)
        expect(column.openSub == nil, "Esc 로 굵기 하위 열 닫힘")
        expect(count() == n13, "하위 열 닫기 시험 되돌리기")

        print("1-4. 굵기 단추 사선이 원 테두리에 닿지 않음")
        let innerR: CGFloat = 9.5
        expect(SizeIcon.slashHalf * 2.squareRoot() + 7 / 2 < innerR, "가장 굵은 사선 끝도 안쪽 원(반지름 9.5) 안에 떨어져 있음")
        snapshot("size-button")

        print("2. 마커·하이라이터·모자이크·스탬프")
        tool(.marker); drag((0.10, 0.60), (0.30, 0.70))
        tool(.highlighter); drag((0.10, 0.80), (0.40, 0.80))
        tool(.pixelate); drag((0.45, 0.55), (0.65, 0.75))
        expect(column.colorButton.alphaValue < 1 && column.sizeButton.alphaValue < 1, "모자이크일 때 색·크기 흐림")
        stamp(.approved); click((0.80, 0.85))
        expect(count() == 9, "주석 9개")
        if case let .stamp(k, _, r, tip)? = canvas.state.annotations.last?.shape {
            expect(k == .approved && r > 0 && tip == nil, "클릭만으로 꼬리 없는 승인됨 스탬프")
        } else { expect(false, "마지막이 스탬프") }
        stamp(.question); drag((0.88, 0.50), (0.95, 0.62))
        if case let .stamp(k, _, _, tip)? = canvas.state.annotations.last?.shape {
            expect(k == .question && tip != nil, "끌면 꼬리 달린 질문 스탬프")
            if case let .stamp(_, c, r, t?)? = canvas.state.annotations.last?.shape {
                expect(abs(t.distance(to: c) - r * EditStyle.defaultTailFactor) < 1, "멀리 끌어도 꼬리 길이는 정해진 길이(반지름 × \(EditStyle.defaultTailFactor))")
            }
        } else { expect(false, "꼬리 스탬프") }
        expect(count() == 10, "주석 10개")
        tool(.arrow)
        expect(column.colorButton.alphaValue == 1, "화살표일 때 색 버튼 보통")
        snapshot("drawn")

        print("2-1. 색·크기 하위 열")
        column.colorButton.performClick(nil)
        pump(0.3)
        expect(column.openSub == .color, "색 하위 열")
        snapshot("color-column")
        column.subButton(matching: Palette.colorNames[4])?.performClick(nil)
        expect(canvas.color.isApproximately(Palette.colors[4]) && column.openSub == nil, "파랑 고름")
        column.sizeButton.performClick(nil)
        column.subButton(matching: Palette.sizeLabels[3])?.performClick(nil)
        expect(canvas.sizeIndex == 3, "크기 '크게' 고름")
        column.sizeButton.performClick(nil)
        column.subButton(matching: Palette.sizeLabels[Palette.defaultSizeIndex])?.performClick(nil)

        print("3. 텍스트 입력")
        tool(.text); click((0.40, 0.90))
        if let editorView = window.firstResponder as? NSTextView {
            editorView.insertText("안녕 Snapmark", replacementRange: NSRange(location: NSNotFound, length: 0))
            snapshot("typing")
            key("\u{1B}", code: 53) // Skitch 처럼 Esc 로 확정
        } else { expect(false, "텍스트 입력 칸에 초점") }
        if case let .text(_, s, _, _)? = canvas.state.annotations.last?.shape {
            expect(s == "안녕 Snapmark", "글 저장됨: \(s)")
        } else { expect(false, "마지막이 텍스트") }
        expect(count() == 11, "주석 11개")

        print("4. 고르기·이동·색·굵기·삭제 (화살표 도구로 주석을 누름)")
        tool(.arrow)
        let before = canvas.state.annotations[0].bounds
        drag((0.10, 0.20), (0.15, 0.25)) // 사각형 왼쪽 변을 잡고 이동
        let after = canvas.state.annotations[0].bounds
        expect(after.minX > before.minX && after.minY > before.minY, "사각형 이동")
        expect(count() == 11, "이동은 새 화살표를 만들지 않음")
        column.colorButton.performClick(nil)
        column.subButton(matching: Palette.colorNames[3])?.performClick(nil)
        expect(canvas.state.annotations[0].color.isApproximately(Palette.colors[3]), "선택한 도형 색 변경")
        column.sizeButton.performClick(nil)
        column.subButton(matching: Palette.sizeLabels[4])?.performClick(nil)
        expect(canvas.state.annotations[0].width == Palette.strokeWidths[4] * canvas.pixelScale, "선택한 도형 굵기 변경")
        window.makeFirstResponder(canvas)
        key("\u{7F}", code: 51)
        expect(count() == 10, "Delete 로 삭제")

        print("5. 되돌리기·다시 실행")
        key("z", code: 6, flags: .command)
        expect(count() == 11, "⌘Z 로 삭제 취소")
        key("Z", code: 6, flags: [.command, .shift])
        expect(count() == 10, "⇧⌘Z 로 다시 실행")
        key("z", code: 6, flags: .command)

        print("5-1. 글 입력 중에 다른 명령")
        let n = count()
        func typeText(_ s: String, at p: (CGFloat, CGFloat)) -> Bool {
            tool(.text); click(p)
            guard let tv = window.firstResponder as? NSTextView else { return false }
            tv.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0))
            return true
        }
        expect(typeText("취소될 글", at: (0.2, 0.5)), "입력 칸 열림")
        key("z", code: 6, flags: .command)
        expect(count() == n && !(window.firstResponder is NSTextView), "입력 중 ⌘Z 는 입력만 취소")

        _ = typeText("여백 글", at: (0.2, 0.5))
        let margin = 40 * canvas.pixelScale
        canvas.expandCanvas(points: 40)
        if case let .text(o, s, _, _)? = canvas.state.annotations.last?.shape {
            expect(s == "여백 글" && abs(o.x - (pixelW * 0.2 + margin)) < 2, "여백 추가 전에 글 확정, 위치도 함께 이동")
        } else { expect(false, "여백 추가 전에 글 확정") }
        key("z", code: 6, flags: .command)
        key("z", code: 6, flags: .command)
        expect(count() == n && canvas.imagePixelSize.width == pixelW, "두 번 되돌리면 원래대로")

        _ = typeText("작은 글", at: (0.2, 0.5))
        canvas.applySize(0)
        key("\u{1B}", code: 53)
        if case let .text(_, _, fs, _)? = canvas.state.annotations.last?.shape {
            expect(fs == Palette.fontSizes[0] * canvas.pixelScale, "입력 중 크기 변경이 글에 적용")
        } else { expect(false, "작은 글 저장") }
        key("z", code: 6, flags: .command)
        expect(count() == n, "작은 글 되돌리기")
        canvas.applySize(Palette.defaultSizeIndex)
        tool(.arrow)

        print("5-2. 글 상자 (Skitch: 글에 맞는 폭, Return 줄바꿈, Esc 확정, 손잡이)")
        func dragView(_ a: CGPoint, _ b: CGPoint) {
            let p1 = canvas.convert(a, to: nil), p2 = canvas.convert(b, to: nil)
            mouse(.leftMouseDown, p1)
            for i in 1...10 {
                let t = CGFloat(i) / 10
                mouse(.leftMouseDragged, NSPoint(x: p1.x + (p2.x - p1.x) * t, y: p1.y + (p2.y - p1.y) * t))
            }
            mouse(.leftMouseUp, p2)
        }
        func mid(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
        func lastText() -> (String, CGFloat, CGFloat?)? {
            if case let .text(_, s, fs, wrap)? = canvas.state.annotations.last?.shape { return (s, fs, wrap) }
            return nil
        }
        let n52 = count()
        // 비교 그림을 Skitch 와 같은 배율로 찍으려고 100% 로 보고, 쓸 자리로 스크롤한다.
        func focus(_ fx: CGFloat, _ fy: CGFloat) {
            let c = canvas.toView(CGPoint(x: pixelW * fx, y: pixelH * fy))
            canvas.scrollToVisible(CGRect(x: c.x - 150, y: c.y - 120, width: 400, height: 300))
        }
        canvas.zoom = 1
        focus(0.2, 0.5)
        expect(typeText("Hello world", at: (0.2, 0.5)), "입력 칸 열림")
        let f0 = canvas.textFieldFrame ?? .zero
        let hf = canvas.textHandleFrames
        expect(f0.width > 20 && f0.width < 300, "상자 폭이 글에 맞음 (\(Int(f0.width))pt, 예전엔 이미지 끝까지)")
        expect(abs((hf[.left]?.maxX ?? -99) - f0.minX) < 0.5 && abs((hf[.right]?.minX ?? -99) - f0.maxX) < 0.5, "양 끝에 막대·손잡이")
        (window.firstResponder as? NSTextView)?.insertText(" again", replacementRange: NSRange(location: NSNotFound, length: 0))
        let f1 = canvas.textFieldFrame ?? .zero
        expect(f1.width > f0.width + 10, "치는 대로 상자가 넓어짐 (\(Int(f0.width)) → \(Int(f1.width)))")
        key("\r", code: 36)
        (window.firstResponder as? NSTextView)?.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        expect((window.firstResponder as? NSTextView)?.string == "Hello world again\nX" && count() == n52, "Return 은 줄바꿈(확정 안 함)")
        let f2 = canvas.textFieldFrame ?? .zero
        expect(f2.height > f1.height * 1.5, "줄바꿈하면 상자가 높아짐")
        if let rh = canvas.textHandleFrames[.right] {
            dragView(mid(rh), CGPoint(x: mid(rh).x - f2.width * 0.55, y: mid(rh).y))
        }
        let f3 = canvas.textFieldFrame ?? .zero
        expect(window.firstResponder is NSTextView, "손잡이를 끌어도 입력은 계속")
        expect(f3.width < f2.width * 0.7 && f3.height > f2.height * 1.2, "오른쪽 손잡이로 폭을 좁히면 줄이 나뉨 (\(Int(f2.width))×\(Int(f2.height)) → \(Int(f3.width))×\(Int(f3.height)))")
        if let lh = canvas.textHandleFrames[.left] {
            dragView(mid(lh), CGPoint(x: mid(lh).x - 30, y: mid(lh).y))
        }
        let f4 = canvas.textFieldFrame ?? .zero
        expect(abs(f4.maxX - f3.maxX) < 1 && f4.minX < f3.minX - 20, "왼쪽 손잡이는 왼쪽 끝만 옮김")
        snapshot("textbox-editing")
        key("\u{1B}", code: 53)
        let committed = lastText()
        expect(count() == n52 + 1 && committed?.0 == "Hello world again\nX" && committed?.2 != nil, "Esc 로 확정, 줄바꿈과 폭 저장")
        let wrap0 = committed?.2 ?? 0, fs0 = committed?.1 ?? 0
        let box0 = canvas.state.annotations.last?.textBox ?? .zero
        expect(abs(box0.height * canvas.displayScale - (f4.height - TextBoxLayout.fieldExtraHeight)) < 3, "확정한 글 높이가 입력 칸과 같음(줄 나눔 같음)")

        tool(.arrow)
        if let tb = canvas.state.annotations.last?.textBox {
            let c = canvas.convert(canvas.toView(CGPoint(x: tb.minX + 4, y: tb.minY + 4)), to: nil)
            mouse(.leftMouseDown, c); mouse(.leftMouseUp, c)
        }
        expect(canvas.selectedTextRect != nil, "화살표 도구로 글을 누르면 글 상자 손잡이")
        snapshot("textbox-selected")
        if let r = canvas.selectedTextHandlePoint(.right) {
            dragView(r, CGPoint(x: r.x + 120, y: r.y))
        }
        expect((lastText()?.2 ?? 0) > wrap0 + 100 && lastText()?.1 == fs0, "고른 글 옆 손잡이: 폭만 넓어짐")
        key("z", code: 6, flags: .command)
        expect(lastText()?.2 == wrap0, "폭 바꾸기 되돌리기")
        if let c = canvas.selectedTextHandlePoint(.corner) {
            dragView(c, CGPoint(x: c.x + 60, y: c.y + 60))
        }
        let big = lastText()
        expect((big?.1 ?? 0) > fs0 * 1.2 && (big?.2 ?? 0) > wrap0 * 1.2, "오른쪽 아래 점: 글자 크기와 폭이 함께 커짐 (\(Int(fs0)) → \(Int(big?.1 ?? 0)))")
        snapshot("textbox-scaled")
        key("z", code: 6, flags: .command)
        expect(lastText()?.1 == fs0, "글자 크기 바꾸기 되돌리기")
        column.sizeButton.performClick(nil)
        column.subButton(matching: Palette.sizeLabels[4])?.performClick(nil)
        expect(lastText()?.1 == Palette.fontSizes[4] * canvas.pixelScale && lastText()?.2 == wrap0, "크기 열: 글자 크기만 바뀌고 폭은 그대로")
        key("z", code: 6, flags: .command)
        canvas.sizeIndex = Palette.defaultSizeIndex
        if let tb = canvas.state.annotations.last?.textBox {
            let c = canvas.convert(canvas.toView(CGPoint(x: tb.minX + 4, y: tb.minY + 4)), to: nil)
            mouse(.leftMouseDown, c, clicks: 2); mouse(.leftMouseUp, c, clicks: 2)
        }
        expect(window.firstResponder is NSTextView && abs((canvas.textFieldFrame?.width ?? 0) - f4.width) < 2, "두 번 누르면 저장된 폭으로 다시 편집")
        key("\u{1B}", code: 53)
        key("z", code: 6, flags: .command)
        key("z", code: 6, flags: .command)
        expect(count() == n52, "글 상자 시험 되돌리기")
        tool(.arrow)

        print("5-3. 주석 손잡이 (끝점·모서리·크기·꼬리 방향, Shift, 되돌리기)")
        let n53 = count()
        let ps = canvas.pixelScale
        func dragPt(_ a: CGPoint, _ b: CGPoint, flags: NSEvent.ModifierFlags = []) {
            let p1 = canvas.convert(a, to: nil), p2 = canvas.convert(b, to: nil)
            mouse(.leftMouseDown, p1, flags: flags)
            for i in 1...10 {
                let t = CGFloat(i) / 10
                mouse(.leftMouseDragged, NSPoint(x: p1.x + (p2.x - p1.x) * t, y: p1.y + (p2.y - p1.y) * t), flags: flags)
            }
            mouse(.leftMouseUp, p2, flags: flags)
        }
        /// 붙여 넣어 고른 주석(붙여 넣기는 12pt 옮겨 놓는다).
        func place(_ shape: Shape) -> Annotation {
            canvas.paste(annotation: Annotation(shape: shape, color: Palette.colors[0], width: Palette.strokeWidths[Palette.defaultSizeIndex] * ps))
            let a = canvas.state.annotations.last!
            canvas.scrollToVisible(CGRect(origin: canvas.toView(a.bounds.origin), size: CGSize(width: 10, height: 10)).insetBy(dx: -260, dy: -200))
            return a
        }
        /// 손잡이를 (dx, dy) 포인트만큼 끈다. 끈 양을 이미지 픽셀로 돌려준다.
        @discardableResult
        func pull(_ h: EditHandle, _ dx: CGFloat, _ dy: CGFloat, flags: NSEvent.ModifierFlags = []) -> CGVector? {
            guard let p = canvas.editHandlePoint(h) else { expect(false, "손잡이 \(h) 보임"); return nil }
            dragPt(p, CGPoint(x: p.x + dx, y: p.y + dy), flags: flags)
            return CGVector(dx: dx / canvas.displayScale, dy: dy / canvas.displayScale)
        }
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool { a.distance(to: b) < 3 * ps }
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 3 * ps }
        func cur() -> Shape { canvas.state.annotations.last!.shape }
        func undoBack(_ a: Annotation, _ what: String) {
            key("z", code: 6, flags: .command)
            expect(canvas.state.annotations.last.map { "\($0.shape)" } == "\(a.shape)" && canvas.state.annotations.count == count(), "\(what) 되돌리기")
        }
        func pt(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint { CGPoint(x: pixelW * fx, y: pixelH * fy) }
        func rc(_ fx: CGFloat, _ fy: CGFloat, _ fw: CGFloat, _ fh: CGFloat) -> CGRect { CGRect(x: pixelW * fx, y: pixelH * fy, width: pixelW * fw, height: pixelH * fh) }

        // 화살표: 끝점을 끌면 방향과 길이가 바뀌고 시작점은 그대로
        let ar = place(.arrow(pt(0.30, 0.30), pt(0.40, 0.36)))
        expect(canvas.editHandlePoints().count == 2, "화살표 손잡이 2개(양 끝)")
        snapshotSelection("handles-arrow")
        if case let .arrow(a0, b0) = ar.shape, let v = pull(.end(1), 40, 50), case let .arrow(a1, b1) = cur() {
            expect(near(a1, a0) && near(b1, CGPoint(x: b0.x + v.dx, y: b0.y + v.dy)), "화살표 끝점 이동, 시작점 그대로")
            undoBack(ar, "화살표 끝점")
        }
        if case let .arrow(a0, b0) = ar.shape, let v = pull(.end(0), -30, 0), case let .arrow(a1, b1) = cur() {
            expect(near(b1, b0) && near(a1, CGPoint(x: a0.x + v.dx, y: a0.y)), "화살표 시작점 이동, 끝점 그대로")
            undoBack(ar, "화살표 시작점")
        }
        if case let .arrow(a0, _) = ar.shape, pull(.end(1), 60, 9, flags: .shift) != nil, case let .arrow(_, b1) = cur() {
            let ang = atan2(b1.y - a0.y, b1.x - a0.x) * 180 / .pi
            expect(abs(ang / 45 - (ang / 45).rounded()) < 0.02, "Shift 로 끌면 45도 단위 (\(Int(ang))도)")
            undoBack(ar, "Shift 끝점")
        }

        // 선
        key("z", code: 6, flags: .command) // 앞 주석 붙여 넣기 되돌리기
        let ln = place(.line(pt(0.30, 0.45), pt(0.42, 0.45)))
        if case let .line(a0, b0) = ln.shape, let v = pull(.end(1), 20, -40), case let .line(a1, b1) = cur() {
            expect(near(a1, a0) && near(b1, CGPoint(x: b0.x + v.dx, y: b0.y + v.dy)), "선 끝점 이동")
            undoBack(ln, "선 끝점")
        }

        // 직사각형: 모서리·변, Shift 는 비율 고정
        key("z", code: 6, flags: .command) // 앞 주석 붙여 넣기 되돌리기
        let rt = place(.rectangle(rc(0.30, 0.30, 0.10, 0.06)))
        expect(canvas.editHandlePoints().count == 4, "사각형 손잡이 4개(모서리만)")
        if let h = canvas.editHandlePoint(.box(.bottomRight)) {
            expect(canvas.cursorKind(atView: h) == .move, "손잡이 위에서는 네 방향 이동 커서(Skitch 와 같음)")
            expect(canvas.cursorKind(atView: CGPoint(x: h.x + 80, y: h.y + 80)) == .tool, "빈 곳에서는 도구 커서")
        }
        snapshotSelection("handles-rect")
        if case let .rectangle(r0) = rt.shape, let v = pull(.box(.bottomRight), 40, 30), case let .rectangle(r1) = cur() {
            expect(near(r1.origin, r0.origin) && near(r1.width, r0.width + v.dx) && near(r1.height, r0.height + v.dy), "사각형 오른쪽 아래 모서리: 크기 변경, 왼쪽 위 그대로")
            undoBack(rt, "사각형 모서리")
        }
        if case let .rectangle(r0) = rt.shape, let v = pull(.box(.topLeft), -30, 25), case let .rectangle(r1) = cur() {
            expect(near(r1.maxX, r0.maxX) && near(r1.maxY, r0.maxY) && near(r1.minX, r0.minX + v.dx) && near(r1.minY, r0.minY + v.dy), "사각형 왼쪽 위 모서리: 오른쪽 아래 그대로")
            undoBack(rt, "사각형 왼쪽 위")
        }
        if case let .rectangle(r0) = rt.shape, pull(.box(.bottomRight), 80, 30, flags: .shift) != nil, case let .rectangle(r1) = cur() {
            expect(abs(r1.width - r1.height) < 0.5 && near(r1.origin, r0.origin) && r1.width < r0.width + 80 / canvas.displayScale, "Shift 모서리: 짧은 쪽에 맞춘 정사각형 (\(Int(r1.width))×\(Int(r1.height)))")
            undoBack(rt, "Shift 모서리")
        }

        // 둥근 사각형·타원·모자이크
        key("z", code: 6, flags: .command) // 앞 주석 붙여 넣기 되돌리기
        let rr = place(.roundedRectangle(rc(0.30, 0.30, 0.10, 0.06)))
        if case let .roundedRectangle(r0) = rr.shape, let v = pull(.box(.topLeft), -20, -20), case let .roundedRectangle(r1) = cur() {
            expect(near(r1.maxX, r0.maxX) && near(r1.maxY, r0.maxY) && near(r1.minX, r0.minX + v.dx) && near(r1.minY, r0.minY + v.dy), "둥근 사각형 왼쪽 위 모서리")
            undoBack(rr, "둥근 사각형")
        }
        key("z", code: 6, flags: .command) // 앞 주석 붙여 넣기 되돌리기
        let el = place(.ellipse(rc(0.30, 0.30, 0.10, 0.06)))
        snapshotSelection("handles-ellipse")
        if case let .ellipse(r0) = el.shape, let v = pull(.box(.bottomLeft), -20, 40), case let .ellipse(r1) = cur() {
            expect(near(r1.maxX, r0.maxX) && near(r1.minY, r0.minY) && near(r1.width, r0.width - v.dx) && near(r1.height, r0.height + v.dy), "타원 왼쪽 아래 모서리")
            undoBack(el, "타원")
        }
        key("z", code: 6, flags: .command) // 앞 주석 붙여 넣기 되돌리기
        let px = place(.pixelate(rc(0.30, 0.30, 0.10, 0.06)))
        if case let .pixelate(r0) = px.shape, let v = pull(.box(.topRight), 50, -20), case let .pixelate(r1) = cur() {
            expect(near(r1.width, r0.width + v.dx) && near(r1.minX, r0.minX) && near(r1.maxY, r0.maxY), "모자이크 오른쪽 위 모서리: 영역 바뀜")
            undoBack(px, "모자이크")
        }

        // 마커·하이라이터: 오른쪽 아래 점 하나. 왼쪽 위를 고정하고 선·굵기를 함께 키우고 줄임
        key("z", code: 6, flags: .command) // 앞 주석 붙여 넣기 되돌리기
        let mk = place(.marker((0..<12).map { i in pt(0.30 + CGFloat(i) * 0.008, 0.32 + 0.02 * sin(CGFloat(i))) }))
        snapshotSelection("handles-marker")
        expect(canvas.editHandlePoints().count == 1, "마커 손잡이 1개")
        if case let .marker(p0) = mk.shape, let h0 = mk.editHandles.first?.1, pull(.scale, 60, 30) != nil, let now = canvas.state.annotations.last, case let .marker(p1) = now.shape {
            let o = mk.scaleAnchor
            let k = CGRect(points: p1).width / CGRect(points: p0).width
            let kh = CGRect(points: p1).height / CGRect(points: p0).height
            let target = CGPoint(x: h0.x + 60 / canvas.displayScale, y: h0.y + 30 / canvas.displayScale)
            expect(k > 1.1 && abs(k - kh) < 0.02 && abs(k - target.distance(to: o) / h0.distance(to: o)) < 0.03 && abs(now.width - mk.width * k) < 0.01 * ps,
                   "마커 점: 같은 비율로 커지고 굵기도 함께 (\(String(format: "%.2f", k))배)")
            expect(near(now.scaleAnchor, o), "마커 왼쪽 위 그대로")
            undoBack(mk, "마커")
        }
        key("z", code: 6, flags: .command) // 앞 주석 붙여 넣기 되돌리기
        let hl = place(.highlighter([pt(0.30, 0.40), pt(0.42, 0.40)]))
        if case let .highlighter(p0) = hl.shape, pull(.scale, -150, -20) != nil, case let .highlighter(p1) = cur() {
            expect(CGRect(points: p1).width < CGRect(points: p0).width * 0.85, "하이라이터 점: 안쪽으로 끌면 줄어듦")
            undoBack(hl, "하이라이터")
        }

        // 스탬프: 크기와 꼬리 끝
        let r0s = Annotation.stampRadius(pixelScale: ps)
        key("z", code: 6, flags: .command) // 앞 주석 붙여 넣기 되돌리기
        let st = place(.stamp(.approved, pt(0.34, 0.34), r0s, CGPoint(x: pt(0.34, 0.34).x + r0s * 1.14, y: pt(0.34, 0.34).y + r0s * 1.14))) // Skitch 와 같은 꼬리 길이(1.83R)
        expect(canvas.editHandlePoints().count == 1, "스탬프 손잡이 1개(둘레 원 위)")
        snapshotSelection("handles-stamp")
        if case let .stamp(_, c0, r0, t0) = st.shape, let t0, let h = canvas.editHandlePoint(.stampTail) {
            let cv = canvas.toView(c0)
            // 둘레 점을 원 반대쪽(왼쪽 아래)으로 돌린다
            dragPt(h, CGPoint(x: cv.x - (h.x - cv.x), y: h.y))
            if case let .stamp(_, c1, r1, t1?) = cur() {
                expect(near(c1, c0) && r1 == r0 && t1.x < c0.x && t1.y > c0.y && abs(t1.distance(to: c0) - t0.distance(to: c0)) < 2,
                       "스탬프 둘레 점: 꼬리 방향만 돌아감(크기·꼬리 길이 그대로)")
            } else { expect(false, "스탬프 꼬리 있음") }
            undoBack(st, "스탬프 꼬리 방향")
        }
        key("z", code: 6, flags: .command) // 앞 주석 붙여 넣기 되돌리기
        let st2 = place(.stamp(.question, pt(0.34, 0.34), r0s, nil))
        if let h = canvas.editHandlePoint(.stampTail) {
            dragPt(h, CGPoint(x: h.x, y: h.y - 120))
            if case let .stamp(_, c1, _, t1?) = cur() { expect(t1.y < c1.y, "꼬리 없던 스탬프에 꼬리가 생김(위쪽)") } else { expect(false, "꼬리 생김") }
            undoBack(st2, "꼬리 만들기")
        }

        print("5-3b. 스탬프 옆 글 띠")
        key("z", code: 6, flags: .command) // 앞 스탬프 붙여 넣기 되돌리기
        let sc = pt(0.34, 0.34)
        let sx = place(.stamp(.rejected, sc, r0s, EditStyle.tailTip(center: sc, radius: r0s, toward: CGPoint(x: sc.x, y: sc.y + 100))))
        func stampNow() -> Annotation? { canvas.state.annotations.first { $0.id == sx.id } }
        let sw = canvas.convert(canvas.toView(sc), to: nil)
        mouse(.leftMouseDown, sw); mouse(.leftMouseUp, sw)
        mouse(.leftMouseDown, sw, clicks: 2); mouse(.leftMouseUp, sw, clicks: 2)
        pump(0.1)
        var stv = window.firstResponder as? NSTextView
        expect(canvas.stampEditID == sx.id && canvas.stampFieldFrame != nil, "스탬프를 두 번 누르면 글 입력 시작")
        expect(stv?.string == StampKind.rejected.label && stv?.selectedRange().length == (StampKind.rejected.label as NSString).length,
               "처음 글은 스탬프 이름(\(StampKind.rejected.label))이고 모두 골라져 있음")
        if let t = stv { t.insertText("다시 확인", replacementRange: t.selectedRange()) }
        pump(0.1)
        snapshot("stamp-text-editing")
        key("\r", code: 36)
        expect(stampNow()?.stampText == "다시 확인" && canvas.stampEditID == nil, "Return 으로 확정: 띠에 \"다시 확인\"")
        if let a = stampNow(), case let .stamp(_, c, r, _) = a.shape {
            let lay = StampLabel.layout(center: c, radius: r, text: "다시 확인")
            expect(a.bounds.contains(lay.pill) && lay.pill.minX == c.x && abs(lay.pill.midY - c.y) < 0.5, "띠는 스탬프 가운데 높이에서 오른쪽으로 뻗음")
            expect(abs(lay.pill.height - r * StampTail.ringFactor * StampLabel.heightFactor) < 0.5, "띠 높이 1.33R")
            // 저장 그림에도 띠가 들어감: 띠 오른쪽 끝 근처가 검다
            if let img = Renderer.flatten(canvas.state, pixelScale: ps) {
                let rep = NSBitmapImageRep(cgImage: img)
                let probe = CGPoint(x: lay.pill.maxX - lay.pill.height * 0.6, y: lay.pill.midY)
                let col = rep.colorAt(x: Int(probe.x), y: Int(probe.y))?.usingColorSpace(.sRGB)
                expect(col.map { $0.redComponent < 0.15 && $0.greenComponent < 0.15 } == true, "저장 그림에 검은 띠가 들어감")
            }
        }
        canvas.clearSelection()
        snapshot("stamp-text")
        let stb = stampNow().map { CGRect(p1: canvas.toView($0.bounds.origin), p2: canvas.toView(CGPoint(x: $0.bounds.maxX, y: $0.bounds.maxY))) } ?? .zero
        let twf = frameInWindow(canvas)
        print("     자르기 \(Int(stb.minX + twf.minX - 30)) \(Int(stb.minY + twf.minY - 30)) \(Int(stb.width + 60)) \(Int(stb.height + 60))")
        key("z", code: 6, flags: .command)
        expect(stampNow()?.stampText == nil && count() > n53, "되돌리기 한 번으로 글만 사라짐")
        // 고른 스탬프 옆 "a" 단추로 시작
        mouse(.leftMouseDown, sw); mouse(.leftMouseUp, sw)
        if let badge = canvas.stampBadgeRect {
            let bw = canvas.convert(CGPoint(x: badge.midX, y: badge.midY), to: nil)
            mouse(.leftMouseDown, bw); mouse(.leftMouseUp, bw)
            pump(0.1)
            expect(canvas.stampEditID == sx.id, "고른 스탬프 옆 a 단추를 누르면 글 입력 시작")
            stv = window.firstResponder as? NSTextView
            if let t = stv { t.insertText("메모", replacementRange: t.selectedRange()) }
            key("\r", code: 36)
            expect(stampNow()?.stampText == "메모", "a 단추로 쓴 글 확정")
        } else { expect(false, "고른 스탬프 옆 a 단추 보임") }
        // 다시 고쳐서 비우면 띠가 사라짐
        mouse(.leftMouseDown, sw, clicks: 2); mouse(.leftMouseUp, sw, clicks: 2)
        pump(0.1)
        stv = window.firstResponder as? NSTextView
        if let t = stv { t.selectAll(nil); t.insertText("", replacementRange: t.selectedRange()) }
        key("\r", code: 36)
        expect(stampNow()?.stampText == nil, "글을 지우면 띠도 사라짐")
        key("z", code: 6, flags: .command)
        expect(stampNow()?.stampText == "메모", "지운 것도 되돌리기로 돌아옴")

        print("5-3c. 모자이크 칸 크기(pt 고정)")
        mosaicChecks()

        key("z", code: 6, flags: .command)
        for _ in 0..<16 where count() > n53 { key("z", code: 6, flags: .command) }
        expect(count() == n53, "손잡이 시험 되돌리기")

        print("5-4. 주석 모양 (흰 테두리 없음, 화살표 그림자, 스탬프 꼬리, 고른 표시)")
        styleChecks(ps: ps)
        let sa = place(.arrow(pt(0.30, 0.30), pt(0.40, 0.36)))
        expect(canvas.selectedID == sa.id, "화살표 고름")
        if let h = canvas.editHandlePoint(.end(1)), let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.visibleRect) {
            // 점: 가운데는 파랗고, 바깥 고리는 흰색(Skitch 와 같이 흰 테두리)
            canvas.cacheDisplay(in: canvas.visibleRect, to: rep)
            let sx = CGFloat(rep.pixelsWide) / canvas.visibleRect.width
            func at(_ dx: CGFloat) -> NSColor? {
                rep.colorAt(x: Int((h.x + dx - canvas.visibleRect.minX) * sx), y: Int((h.y - canvas.visibleRect.minY) * sx))?.usingColorSpace(.sRGB)
            }
            let ringOffset = EditHandleLayout.radius + EditHandleLayout.ringWidth / 2
            let centre = at(0), ring = at(ringOffset)
            expect(centre.map { $0.blueComponent - $0.redComponent > 0.25 } == true && ring.map { $0.redComponent > 0.9 && $0.greenComponent > 0.9 && $0.blueComponent > 0.9 } == true,
                   "손잡이 점: 파란 점 + 바깥 흰 테두리")
        }
        snapshotSelection("style-arrow-selected")
        _ = place(.rectangle(rc(0.42, 0.28, 0.08, 0.06)))
        canvas.clearSelection()
        pump(0.1)
        snapshot("style-shapes")
        let shapesBox = CGRect(p1: canvas.toView(sa.bounds.origin), p2: canvas.toView(CGPoint(x: pixelW * 0.52, y: pixelH * 0.36)))
        let wf = frameInWindow(canvas)
        let sb = shapesBox.insetBy(dx: -40, dy: -40).offsetBy(dx: wf.minX, dy: wf.minY)
        print("     자르기 \(Int(sb.minX)) \(Int(sb.minY)) \(Int(sb.width)) \(Int(sb.height))")
        key("z", code: 6, flags: .command)
        key("z", code: 6, flags: .command)
        expect(count() == n53, "모양 시험 되돌리기")

        // 크기 비교 그림: Skitch 보통 크기 화살표(길이 약 224pt)와 같은 길이·방향, 사각형·마커·하이라이터·글 3단계
        let o = pt(0.30, 0.30)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o.x + x * ps, y: o.y + y * ps) }
        let base = count()
        let wDefault = Palette.strokeWidths[Palette.defaultSizeIndex] * ps
        let sizeShapes: [Annotation] = [
            Annotation(shape: .arrow(p(0, 0), p(200, 101)), color: Palette.colors[0], width: wDefault),
            Annotation(shape: .rectangle(CGRect(origin: p(240, 0), size: CGSize(width: 200 * ps, height: 150 * ps))), color: Palette.colors[0], width: wDefault),
            Annotation(shape: .marker([p(0, 150), p(60, 190), p(120, 150), p(180, 190)]), color: Palette.colors[0], width: wDefault),
            Annotation(shape: .highlighter([p(0, 220), p(200, 220)]), color: Palette.colors[0], width: wDefault),
        ] + [0, 2, 4].enumerated().map { n, i in
            Annotation(shape: .text(p(240 + CGFloat(n) * 90, 170), "Ab", Palette.fontSizes[i] * ps, nil), color: Palette.colors[0], width: wDefault)
        }
        for a in sizeShapes { canvas.paste(annotation: a) }
        canvas.clearSelection()
        canvas.scrollToVisible(CGRect(p1: canvas.toView(p(-20, -20)), p2: canvas.toView(p(560, 300))))
        pump(0.1)
        snapshot("size-compare")
        let sbox = CGRect(p1: canvas.toView(p(-20 + 12, -20 + 12)), p2: canvas.toView(p(560 + 12, 300 + 12))).offsetBy(dx: frameInWindow(canvas).minX, dy: frameInWindow(canvas).minY)
        print("     자르기 \(Int(sbox.minX)) \(Int(sbox.minY)) \(Int(sbox.width)) \(Int(sbox.height))")
        for _ in 0..<sizeShapes.count where count() > base { key("z", code: 6, flags: .command) }
        expect(count() == base, "크기 비교 그림 되돌리기")
        canvas.zoom = nil
        tool(.arrow)

        print("6. 복사")
        NSPasteboard.general.clearContents()
        key("c", code: 8, flags: [.command, .shift])
        let copied = NSImage(pasteboard: NSPasteboard.general)
        let rep = copied?.representations.first
        expect(rep?.pixelsWide == Int(pixelW), "⇧⌘C 이미지 복사: 원래 픽셀 크기 (\(rep?.pixelsWide ?? 0))")

        print("7. 자르기 띠 (Skitch 06-crop-mode)")
        let strip = editor.cropStrip
        tool(.crop)
        pump(0.2)
        expect(column.colorButton.alphaValue < 1, "자르기일 때 색 흐림")
        expect(!strip.isHidden && frameInWindow(strip).minY == WindowLayout.topChrome && frameInWindow(strip).height == CropStripLayout.height,
               "캔버스 위에 자르기 띠")
        expect(canvas.cropRect == canvas.fullImageRect, "처음엔 이미지 전체 선택")
        expect(strip.widthField.stringValue == "\(Int(pixelW))" && strip.heightField.stringValue == "\(Int(pixelH))", "띠 숫자 = 이미지 크기")
        expect(!editor.dragTab.isVisible, "자르기 중에는 끌어내기 탭 숨김")
        let applyF = frameInWindow(strip.applyButton), cancelF = frameInWindow(strip.cancelButton)
        expect(applyF.size == CropStripLayout.buttonSize && applyF.maxX == frameInWindow(strip).maxX - CropStripLayout.rightInset
               && applyF.minX - cancelF.maxX == CropStripLayout.buttonGap, "취소·적용 버튼 오른쪽 (\(cancelF.minX), \(applyF.minX))")
        let wF = frameInWindow(strip.widthField), hF = frameInWindow(strip.heightField)
        expect(abs((wF.minX + hF.maxX) / 2 - frameInWindow(editor.scrollView).midX) <= 1, "너비 x 높이 칸 가운데")
        expect(abs(canvas.displayScale - min((editor.scrollView.contentSize.width - 2 * CanvasLayout.cropFitMargin) / pixelW,
                                              (editor.scrollView.contentSize.height - 2 * CanvasLayout.cropFitMargin) / pixelH)) < 0.001,
               "자르기 모드 맞춤 여백 67")
        snapshot("crop-mode")
        // 오른쪽 변 가운데 손잡이를 왼쪽으로
        drag((1.0, 0.5), (0.8, 0.5))
        expect(abs((canvas.cropRect?.width ?? 0) - pixelW * 0.8) < 3 && canvas.cropRect?.height == pixelH, "오른쪽 손잡이 끌기")
        expect(strip.widthField.stringValue == "\(Int(canvas.cropRect!.width.rounded()))", "띠 너비 칸이 따라 바뀜")
        // 왼쪽 위 모서리 손잡이
        drag((0.0, 0.0), (0.1, 0.2))
        expect(abs((canvas.cropRect?.minX ?? 0) - pixelW * 0.1) < 3 && abs((canvas.cropRect?.minY ?? 0) - pixelH * 0.2) < 3, "모서리 손잡이 끌기")
        snapshot("crop-handles")
        // 새로 끌기
        drag((0.30, 0.30), (0.60, 0.70))
        expect(abs((canvas.cropRect?.width ?? 0) - pixelW * 0.3) < 3 && abs((canvas.cropRect?.height ?? 0) - pixelH * 0.4) < 3, "새 영역 끌기")
        // 숫자 입력
        strip.widthField.stringValue = "1000"
        strip.typed(strip.widthField)
        strip.heightField.stringValue = "500"
        strip.typed(strip.heightField)
        expect(canvas.cropRect?.size == CGSize(width: 1000, height: 500), "숫자로 자르기 크기")
        key("\r", code: 36)
        expect(canvas.imagePixelSize == CGSize(width: 1000, height: 500), "Enter = 적용 (\(canvas.imagePixelSize))")
        expect(canvas.tool == .arrow && strip.isHidden && editor.dragTab.isVisible, "적용하면 앞 도구로, 띠 닫힘, 탭 다시 보임")
        snapshot("cropped")
        key("z", code: 6, flags: .command)
        expect(canvas.imagePixelSize.width == pixelW, "자르기 되돌리기")

        tool(.crop)
        drag((0.2, 0.2), (0.5, 0.5))
        strip.cancelButton.performClick(nil)
        expect(canvas.imagePixelSize.width == pixelW && canvas.tool == .arrow && canvas.cropRect == nil, "취소 버튼")
        tool(.crop)
        drag((0.2, 0.2), (0.5, 0.5))
        key("\u{1b}", code: 53)
        expect(canvas.imagePixelSize.width == pixelW && canvas.tool == .arrow, "Esc = 취소")

        print("7-1. 크기 조정 모드")
        tool(.crop)
        strip.resizeIconButton.performClick(nil)
        expect(canvas.cropMode == .resize && strip.mode == .resize, "크기 조정 아이콘")
        strip.widthField.stringValue = "\(Int(pixelW / 2))"
        strip.typed(strip.widthField)
        expect(strip.heightField.stringValue == "\(Int((pixelH / 2).rounded()))", "비율 유지: 높이 \(strip.heightField.stringValue)")
        let fit = min((editor.scrollView.contentSize.width - 2 * CanvasLayout.cropFitMargin) / pixelW,
                      (editor.scrollView.contentSize.height - 2 * CanvasLayout.cropFitMargin) / pixelH)
        expect(abs(canvas.displayScale - fit / 2) < 0.001, "미리보기: 화면에서 반으로")
        snapshot("resize-preview")
        strip.toggleButton.performClick(nil)
        expect(canvas.cropMode == .crop && canvas.resizePreview == 1, "토글로 자르기로 돌아가면 미리보기 취소")
        strip.toggleButton.performClick(nil)
        strip.widthField.stringValue = "\(Int(pixelW / 2))"
        strip.typed(strip.widthField)
        strip.applyButton.performClick(nil)
        expect(abs(canvas.imagePixelSize.width - pixelW / 2) <= 1 && abs(canvas.imagePixelSize.height - pixelH / 2) <= 1, "적용: 이미지 반 크기")
        expect(canvas.tool == .arrow, "적용 뒤 앞 도구")
        key("z", code: 6, flags: .command)
        expect(canvas.imagePixelSize.width == pixelW, "크기 조정 되돌리기")

        print("7-2. 입력하면 새 텍스트")
        let n7 = count()
        UserDefaults.standard.set(true, forKey: DefaultsKey.typeToCreateText.rawValue)
        tool(.arrow)
        key("h", code: 4)
        if let tv = window.firstResponder as? NSTextView {
            expect(tv.string == "h", "글자 키로 글 입력 시작")
            tv.insertText("i", replacementRange: NSRange(location: NSNotFound, length: 0))
            key("\u{1B}", code: 53)
        } else { expect(false, "글자 키로 입력 칸 열림") }
        if case let .text(o, str, _, _)? = canvas.state.annotations.last?.shape {
            expect(str == "hi" && canvas.fullImageRect.contains(o), "입력한 글 'hi' 가 이미지 안에")
        } else { expect(false, "입력한 글 저장") }
        expect(count() == n7 + 1, "주석 하나 늘어남")
        key("z", code: 6, flags: .command)
        UserDefaults.standard.set(false, forKey: DefaultsKey.typeToCreateText.rawValue)
        key("r", code: 15)
        expect(canvas.tool == .rectangle && !(window.firstResponder is NSTextView), "설정을 끄면 R 은 사각형 도구")
        UserDefaults.standard.set(true, forKey: DefaultsKey.typeToCreateText.rawValue)
        tool(.arrow)
        expect(count() == n7, "되돌리기")

        print("8. 크기 조정·여백·확장 버튼")
        canvas.resizeImage(scale: 0.5)
        expect(abs(canvas.imagePixelSize.width - pixelW / 2) <= 1, "50% 크기 조정")
        key("z", code: 6, flags: .command)
        menu("이미지", "여백 추가")
        expect(canvas.imagePixelSize.width == pixelW + 80 * canvas.pixelScale, "메뉴 '여백 추가'(사방)")
        key("z", code: 6, flags: .command)
        let rightBtn = canvas.expandButtons[.right]!
        expect(abs(frameInWindow(rightBtn).minX - (canvas.convert(canvas.imageViewRect, to: nil).maxX + CanvasLayout.expandButtonGap)) < 1,
               "오른쪽 확장 버튼이 이미지 오른쪽 11pt 밖")
        let firstX = canvas.state.annotations.first.map { $0.bounds.minX } ?? 0
        rightBtn.performClick(nil)
        expect(canvas.imagePixelSize.width == pixelW + CanvasLayout.expandStep * canvas.pixelScale
               && canvas.imagePixelSize.height == pixelH, "오른쪽으로만 확장")
        expect(canvas.state.annotations.first.map { $0.bounds.minX } == firstX, "오른쪽 확장은 주석을 옮기지 않음")
        key("z", code: 6, flags: .command)
        canvas.expandButtons[.top]!.performClick(nil)
        expect(canvas.imagePixelSize.height == pixelH + CanvasLayout.expandStep * canvas.pixelScale, "위로 확장")
        snapshot("expanded")
        key("z", code: 6, flags: .command)

        print("9. 회전·대칭 (주석도 함께)")
        let rect0 = canvas.state.annotations[0].bounds
        menu("이미지", "시계 방향으로 회전")
        expect(canvas.imagePixelSize == CGSize(width: pixelH, height: pixelW), "시계 방향 회전: 가로·세로 바뀜")
        let rot = canvas.state.annotations[0].bounds
        expect(abs(rot.minX - (pixelH - rect0.maxY)) < 2 && abs(rot.minY - rect0.minX) < 2, "회전 후 사각형 위치")
        snapshot("rotated")
        menu("이미지", "시계 반대 방향으로 회전")
        let back = canvas.state.annotations[0].bounds
        expect(canvas.imagePixelSize.width == pixelW && abs(back.minX - rect0.minX) < 2 && abs(back.minY - rect0.minY) < 2, "반대로 돌리면 제자리")
        menu("이미지", "대칭")
        let flipped = canvas.state.annotations[0].bounds
        expect(abs(flipped.minX - (pixelW - rect0.maxX)) < 2 && abs(flipped.minY - rect0.minY) < 2, "좌우 대칭 후 사각형 위치")
        if let t = canvas.state.annotations.first(where: { $0.isText }), case let .text(o, _, _, _) = t.shape {
            expect(o.x >= 0 && o.x < pixelW, "대칭 후 글이 이미지 안")
        }
        key("z", code: 6, flags: .command)
        key("z", code: 6, flags: .command)
        key("z", code: 6, flags: .command)
        expect(canvas.imagePixelSize.width == pixelW && abs(canvas.state.annotations[0].bounds.minX - rect0.minX) < 2, "되돌리기로 원래대로")

        print("10. 아래 막대: 배율·이름·형식")
        let bar = editor.bottomBar
        expect(bar.zoomButton.text == canvas.zoomLabel && bar.zoomButton.text.hasSuffix("%"), "배율 표시 \(bar.zoomButton.text)")
        expect(abs(canvas.displayScale - canvas.fitScale) < 0.0001, "기본은 창에 맞춤")
        let item100 = NSMenuItem(title: ZoomLevel.p100.label, action: nil, keyEquivalent: "")
        item100.tag = ZoomLevel.p100.rawValue
        editor.zoomTo(item100)
        expect(bar.zoomButton.text == "100%" && canvas.frame.width > editor.scrollView.contentSize.width, "100% 에서 창보다 크면 스크롤")
        snapshot("zoom100")
        key("0", code: 29, flags: .command)
        expect(canvas.zoom == nil, "⌘0 창에 맞춤")
        expect(bar.nameButton.text == "ui-test", "이름 표시")
        bar.nameButton.performClick(nil)
        if let f = bar.nameField {
            snapshot("name-edit")
            f.stringValue = "새 이름"
            bar.finishRename()
        } else { expect(false, "이름 편집 칸") }
        expect(editor.documentName == "새 이름" && bar.nameButton.text == "새 이름", "이름 바꾸기")
        let jpg = NSMenuItem(title: ExportFormat.jpeg.label, action: nil, keyEquivalent: "")
        jpg.tag = ExportFormat.jpeg.rawValue
        editor.formatChosen(jpg)
        expect(bar.formatButton.text == ".jpg" && editor.dragTab.tabView.format == .jpeg, "형식 JPG, 끌어내기 탭도 JPG")
        let png = NSMenuItem(title: ExportFormat.png.label, action: nil, keyEquivalent: "")
        png.tag = ExportFormat.png.rawValue
        editor.formatChosen(png)
        expect(bar.sizeLabel.stringValue == "\(Int(pixelW)) x \(Int(pixelH))", "픽셀 크기 \(bar.sizeLabel.stringValue)")

        print("11. 모든 주석 지우기")
        menu("편집", "모든 주석 지우기")
        expect(count() == 0, "모든 주석 지움")
        key("z", code: 6, flags: .command)
        expect(count() > 0, "되돌리기")

        print("12. 최종 이미지 저장")
        if let img = canvas.flattened(), let data = Renderer.data(img, format: .png, pixelScale: canvas.pixelScale) {
            try? data.write(to: outDir.appendingPathComponent("final.png"))
            expect(img.width == Int(pixelW), "최종 이미지 크기 유지")
            if let pdf = Renderer.data(img, format: .pdf, pixelScale: canvas.pixelScale), let ns = NSImage(data: pdf),
               let (pcg, pscale) = Renderer.load(nsImage: ns) {
                expect(pscale == 2 && abs(CGFloat(pcg.width) - pixelW * 2 / canvas.pixelScale) < 2,
                       "PDF 를 2배 선명도로 열기 (\(pcg.width)px, 배율 \(pscale))")
            } else { expect(false, "PDF 다시 열기") }
            for f in ExportFormat.allCases {
                expect((Renderer.data(img, format: f, pixelScale: canvas.pixelScale)?.count ?? 0) > 0, "\(f.label) 내보내기")
            }
        } else { expect(false, "최종 이미지") }
        snapshot("final")

        print("13. 영역 캡처 화면 (Skitch 08-area-capture-overlay)")
        testCaptureOverlay()

        print("15. 창 하나만 쓰기 (새 이미지는 같은 창에)")
        testSingleWindow()

        print("16. 새 버전 확인")
        testUpdater()

        finish(nil)
    }

    private func testUpdater() {
        func v(_ s: String) -> AppVersion? { AppVersion(s) }
        expect(v("v0.2.1")! == v("0.2.1")! && v("0.2")! == v("0.2.0")!, "버전 읽기(v 붙음, 자리 수 다름)")
        expect(v("0.10.0")! > v("0.9.9")! && v("1.0")! > v("0.99.99")! && v("0.2.1")! < v("0.2.2")!, "버전을 숫자로 비교")
        expect(v("abc") == nil && v("1..2") == nil && v("") == nil, "잘못된 버전 거름")

        func feed(tag: String, draft: Bool = false, asset: String? = nil, digest: String? = "sha256:ABCD") -> Data {
            let name = asset ?? "Snapmark-\(tag.dropFirst()).zip"
            var a: [String: Any] = ["name": name, "browser_download_url": "https://example.invalid/\(name)"]
            if let digest { a["digest"] = digest }
            let obj: [String: Any] = ["tag_name": tag, "draft": draft, "prerelease": false,
                                      "html_url": "https://example.invalid/r", "assets": [a]]
            return try! JSONSerialization.data(withJSONObject: obj)
        }
        /// 읽기 결과: 오류면 ok == false.
        func parsed(_ d: Data) -> (ok: Bool, info: ReleaseInfo?) {
            do { return (true, try UpdateEngine.parse(d)) } catch { return (false, nil) }
        }
        let info = parsed(feed(tag: "v0.3.0")).info
        expect(info?.version == v("0.3.0") && info?.sha256 == "abcd" && info?.zipURL.lastPathComponent == "Snapmark-0.3.0.zip",
               "릴리즈 정보 읽기(버전, 파일, SHA-256)")
        let draft = parsed(feed(tag: "v0.3.0", draft: true))
        expect(draft.ok && draft.info == nil, "초안 릴리즈는 무시")
        expect(!parsed(feed(tag: "v0.3.0", asset: "other.zip")).ok, "압축 파일 없으면 오류")
        let noDigest = parsed(feed(tag: "v0.3.0", digest: nil))
        expect(noDigest.ok && noDigest.info?.sha256 == nil, "SHA-256 없는 릴리즈도 읽음")

        // 확인 창: 지금 버전 0.2.1, 새 버전 0.3.0
        setenv(UpdateConfig.currentVersionEnv, "0.2.1", 1)
        let key = DefaultsKey.skippedUpdateVersion.rawValue
        UserDefaults.standard.removeObject(forKey: key)
        guard let newer = info else { expect(false, "릴리즈 정보"); return }
        var choices: [AppVersion] = []
        Updater.choiceOverride = { choices.append($0.version); return .later }
        var p0 = Updater.promptCount
        Updater.shared.handle(.success(newer), userInitiated: false)
        expect(Updater.promptCount == p0 + 1 && choices.last == v("0.3.0"), "새 버전이면 알림")

        p0 = Updater.promptCount
        Updater.shared.handle(.success(parsed(feed(tag: "v0.2.1")).info), userInitiated: false)
        Updater.shared.handle(.success(nil), userInitiated: false)
        Updater.shared.handle(.failure(UpdateError.digestMismatch), userInitiated: false)
        expect(Updater.promptCount == p0, "같은 버전·릴리즈 없음·자동 확인 실패는 조용히 넘김")

        Updater.choiceOverride = { _ in .skip }
        Updater.shared.handle(.success(newer), userInitiated: false)
        expect(UserDefaults.standard.string(forKey: key) == "0.3.0", "이 버전 건너뛰기 저장")
        Updater.choiceOverride = { _ in .later }
        p0 = Updater.promptCount
        Updater.shared.handle(.success(newer), userInitiated: false)
        expect(Updater.promptCount == p0, "건너뛴 버전은 자동 확인에서 다시 묻지 않음")
        Updater.shared.handle(.success(newer), userInitiated: true)
        expect(Updater.promptCount == p0 + 1, "메뉴에서 확인하면 건너뛴 버전도 알림")
        let newest = parsed(feed(tag: "v0.4.0")).info
        Updater.shared.handle(.success(newest), userInitiated: false)
        expect(Updater.promptCount == p0 + 2, "더 새 버전은 다시 알림")
        Updater.choiceOverride = nil
        UserDefaults.standard.removeObject(forKey: key)

        expect(menuItemTitled("업데이트 확인…") != nil, "메뉴에 업데이트 확인")
        let alert = Updater.makeAlert(newer, current: v("0.2.1")!)
        expect(alert.buttons.map(\.title) == ["지금 업데이트", "나중에", "이 버전 건너뛰기"], "알림 단추 3개")
        alert.beginSheetModal(for: window) { _ in }
        pump(0.6)
        snapshotWindow(window, "update-alert")
        window.endSheet(alert.window)
        pump(0.3)
        unsetenv(UpdateConfig.currentVersionEnv)
    }

    private func menuItemTitled(_ title: String) -> NSMenuItem? {
        func find(_ m: NSMenu) -> NSMenuItem? {
            for i in m.items {
                if i.title == title { return i }
                if let sub = i.submenu, let f = find(sub) { return f }
            }
            return nil
        }
        return NSApp.mainMenu.flatMap(find)
    }

    private func overlayEvent(_ type: NSEvent.EventType, _ w: NSWindow, _ global: CGPoint) {
        let local = CGPoint(x: global.x - w.frame.minX, y: global.y - w.frame.minY)
        let e = NSEvent.mouseEvent(with: type, location: local, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        w.sendEvent(e)
    }

    private func overlayDrag(_ w: NSWindow, _ a: CGPoint, _ b: CGPoint) {
        overlayEvent(.leftMouseDown, w, a)
        for i in 1...10 {
            let t = CGFloat(i) / 10
            overlayEvent(.leftMouseDragged, w, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        overlayEvent(.leftMouseUp, w, b)
    }

    private func testCaptureOverlay() {
        // 계산
        let sel = CGRect(x: 100, y: 200, width: 400, height: 300)
        expect(AreaCaptureController.screencaptureRect(sel, primaryHeight: 1000) == CGRect(x: 100, y: 500, width: 400, height: 300),
               "screencapture -R 좌표(왼쪽 위 원점)")
        let pf = AreaCaptureController.panelFrame(for: sel, in: CGRect(x: 0, y: 0, width: 1500, height: 1000))
        expect(pf.maxX == sel.maxX + CaptureOverlayLayout.panelOffsetFromCorner.width && pf.minY == sel.minY - CaptureOverlayLayout.panelOffsetFromCorner.height
               && pf.size == CaptureOverlayLayout.panelSize, "패널 자리: 선택 오른쪽 아래 모서리 기준")
        let edge = AreaCaptureController.panelFrame(for: CGRect(x: 1400, y: 5, width: 90, height: 50), in: CGRect(x: 0, y: 0, width: 1500, height: 1000))
        expect(edge.maxX <= 1500 - CaptureOverlayLayout.screenMargin && edge.minY >= CaptureOverlayLayout.screenMargin, "패널이 화면 밖으로 안 나감")
        expect(CaptureCommand.matching(keyCode: kVK_ANSI_5, flags: [.command, .shift, .option]) == .previousArea
               && CaptureCommand.matching(keyCode: kVK_ANSI_W, flags: [.command, .shift]) == .window
               && CaptureCommand.matching(keyCode: kVK_ANSI_5, flags: [.command]) == nil, "캡처 메뉴 단축키를 키 위치로 맞춤")

        // 실제 화면
        UserDefaults.standard.set(true, forKey: DefaultsKey.showCaptureOptions.rawValue)
        var result: AreaCaptureResult?
        guard let ctl = AreaCaptureController.begin(completion: { result = $0 }) else { expect(false, "오버레이 시작"); return }
        pump(0.3)
        expect(ctl.windows.count == NSScreen.screens.count, "모니터마다 오버레이 창 (\(ctl.windows.count))")
        expect(zip(ctl.windows, NSScreen.screens).allSatisfy { $0.frame == $1.frame && $0.level == .screenSaver }, "창이 모니터 전체를 덮음")
        let w = ctl.windows[0], f = w.frame
        let a = CGPoint(x: f.minX + 300, y: f.maxY - 250), b = CGPoint(x: a.x + 400, y: a.y - 300)
        overlayEvent(.mouseMoved, w, a)
        snapshotWindow(w, "overlay-crosshair")
        overlayDrag(w, a, b)
        expect(ctl.selection == CGRect(x: a.x, y: b.y, width: 400, height: 300), "끌어서 400×300 선택")
        expect(ctl.panel.superview != nil && ctl.panel.widthField.stringValue == "400" && ctl.panel.heightField.stringValue == "300",
               "패널: 너비 400 높이 300")
        let pFrame = ctl.panel.convert(ctl.panel.bounds, to: nil).offsetBy(dx: f.minX, dy: f.minY)
        expect(pFrame == AreaCaptureController.panelFrame(for: ctl.selection!, in: f), "패널이 영역 오른쪽 아래에")
        expect(ctl.panel.optionsBox.state == .on && ctl.panel.captureButton.keyEquivalent == "\r", "고급 옵션 표시 체크, 캡처가 기본 버튼")
        snapshotWindow(w, "overlay-panel")
        // 숫자 입력·스테퍼·비율 고정
        ctl.panel.widthField.stringValue = "500"
        ctl.panel.fieldTyped(ctl.panel.widthField)
        expect(ctl.selection?.size == CGSize(width: 500, height: 300) && ctl.selection?.maxY == a.y, "너비 500 입력(위쪽 모서리 그대로)")
        ctl.panel.heightStepper.integerValue = 301
        ctl.panel.stepped(ctl.panel.heightStepper)
        expect(ctl.selection?.height == 301, "높이 스테퍼")
        ctl.panel.linkButton.performClick(nil)
        expect(ctl.aspectLocked, "비율 고정 켬")
        ctl.panel.widthField.stringValue = "250"
        ctl.panel.fieldTyped(ctl.panel.widthField)
        expect(ctl.selection?.size == CGSize(width: 250, height: (250 * 301.0 / 500).rounded()), "비율 고정: 높이 따라감 \(ctl.selection!.size)")
        ctl.panel.linkButton.performClick(nil)
        // 모서리 손잡이 끌기·안쪽 끌어 옮기기
        // (오른쪽 아래 손잡이는 Skitch 처럼 패널에 가려지므로 왼쪽 위 손잡이로 시험한다.)
        let s0 = ctl.selection!
        overlayDrag(w, CGPoint(x: s0.minX, y: s0.maxY), CGPoint(x: s0.minX - 50, y: s0.maxY + 40))
        expect(ctl.selection == CGRect(x: s0.minX - 50, y: s0.minY, width: s0.width + 50, height: s0.height + 40), "왼쪽 위 손잡이로 크기 조정 \(ctl.selection!)")
        let s1 = ctl.selection!
        let grab = CGPoint(x: s1.minX + 20, y: s1.maxY - 20)
        overlayDrag(w, grab, CGPoint(x: grab.x + 30, y: grab.y - 20))
        expect(ctl.selection == s1.offsetBy(dx: 30, dy: -20), "안쪽을 끌어 옮기기")
        // Esc
        let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                   context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        w.makeFirstResponder(w.contentView)
        w.sendEvent(esc)
        expect(result == .cancelled && AreaCaptureController.current == nil && !w.isVisible, "Esc 로 취소, 창 닫힘")

        // 고급 옵션을 끄면 마우스를 떼자마자 캡처
        UserDefaults.standard.set(false, forKey: DefaultsKey.showCaptureOptions.rawValue)
        result = nil
        if let c2 = AreaCaptureController.begin(completion: { result = $0 }) {
            pump(0.2)
            let w2 = c2.windows[0]
            overlayDrag(w2, a, b)
            expect(result == .area(CGRect(x: a.x, y: b.y, width: 400, height: 300)), "옵션 끔: 떼자마자 캡처 결정")
            expect(AreaCaptureController.current == nil, "오버레이 닫힘")
        } else { expect(false, "두 번째 오버레이") }
        UserDefaults.standard.set(true, forKey: DefaultsKey.showCaptureOptions.rawValue)

        // 패널 버튼: 시간 예약·전체 화면·캡처
        for (button, want) in [("timer", "timed"), ("full", "full"), ("capture", "area")] {
            result = nil
            guard let c = AreaCaptureController.begin(completion: { result = $0 }) else { continue }
            pump(0.2)
            overlayDrag(c.windows[0], a, b)
            switch button {
            case "timer": c.panel.timerButton.performClick(nil)
            case "full": c.panel.fullScreenButton.performClick(nil)
            default: c.panel.captureButton.performClick(nil)
            }
            let ok: Bool
            switch (want, result) {
            case ("timed", .timedArea?), ("area", .area?): ok = true
            case let ("full", .fullScreen(r)?): ok = r == NSScreen.screens[0].frame
            default: ok = false
            }
            expect(ok, "패널 버튼 \(button) → \(String(describing: result))")
        }

        print("14. 시간 예약 카운트다운")
        var fired = false
        if let cd = CountdownController.start(seconds: 2, completion: { fired = true }) {
            pump(0.2)
            expect(cd.window.isVisible && cd.text == "2", "가운데 큰 숫자 2")
            let sc = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.screens[0]
            expect(abs(cd.window.frame.midX - sc.frame.midX) < 1 && abs(cd.window.frame.midY - sc.frame.midY) < 1, "화면 가운데")
            snapshotWindow(cd.window, "countdown")
            pump(1.1)
            expect(cd.text == "1", "1초 뒤 1")
            let deadline = Date().addingTimeInterval(2.5)
            while !fired, Date() < deadline { pump(0.1) }
            expect(fired && !cd.window.isVisible && CountdownController.current == nil,
                   "끝나면 창 내리고 찍기 호출 (fired=\(fired) visible=\(cd.window.isVisible) current=\(CountdownController.current != nil) 남은=\(cd.remainingSeconds))")
        } else { expect(false, "카운트다운 시작") }
    }

    private func testSingleWindow() {
        guard let app, let blank = Renderer.blank(width: 400, height: 300),
              let other = Renderer.blank(width: 640, height: 480) else { expect(false, "시험 이미지"); return }
        let windows = { NSApp.windows.filter { $0.windowController is EditorWindowController && $0.isVisible }.count }
        let before = app.editors.count
        let prompts = { EditorWindowController.replacePromptCount }

        // 주석이 있는 노트 → 취소하면 그대로
        expect(count() > 0, "주석이 있는 상태에서 시작")
        let annotationsBefore = count()
        EditorWindowController.replaceChoiceOverride = { .cancel }
        var p0 = prompts()
        let r1 = app.openEditor(image: other, pixelScale: 1, title: "다른 이미지")
        expect(r1 === editor && prompts() == p0 + 1, "저장 안 한 노트에 새 이미지 → 확인 창")
        expect(count() == annotationsBefore && canvas.imagePixelSize.width != 640, "취소 → 기존 노트 그대로")
        expect(app.editors.count == before && windows() == 1, "창 수 그대로 1개 (\(windows()))")

        // 지우고 바꾸기 → 같은 창에 새 이미지, 주석·되돌리기 비움
        EditorWindowController.replaceChoiceOverride = { .discard }
        p0 = prompts()
        let r2 = app.openEditor(image: other, pixelScale: 1, title: "다른 이미지")
        expect(r2 === editor && prompts() == p0 + 1, "지우고 바꾸기 → 같은 창")
        expect(canvas.imagePixelSize == CGSize(width: 640, height: 480) && count() == 0 && !canvas.canUndo,
               "새 이미지 640x480, 주석·되돌리기 없음")
        expect(editor.bottomBar.nameButton.text == "다른 이미지" && !editor.isDirty, "이름 바뀜, 수정 표시 없음")
        expect(app.editors.count == before && windows() == 1, "창 수 1개 (\(windows()))")
        snapshot("replaced")

        // 손대지 않은 캡처도 저장 전이면 묻는다
        p0 = prompts()
        _ = app.openEditor(image: blank, pixelScale: 1, title: AppInfo.blankTitle, hasContent: false)
        expect(prompts() == p0 + 1 && canvas.imagePixelSize.width == 400, "손대지 않은 캡처도 확인 후 바꿈")

        // 빈 캔버스는 묻지 않고 바꾼다
        p0 = prompts()
        _ = app.openEditor(image: other, pixelScale: 1, title: "세 번째")
        expect(prompts() == p0 && canvas.imagePixelSize.width == 640, "빈 캔버스는 묻지 않고 바꿈")

        // 끌어 놓기 경로도 같은 창으로
        let url = outDir.appendingPathComponent("drop.png")
        if let data = Renderer.data(blank, format: .png, pixelScale: 1) { try? data.write(to: url) }
        EditorWindowController.replaceChoiceOverride = { .discard }
        canvas.onOpenImage?(url)
        pump(0.2)
        expect(canvas.imagePixelSize.width == 400 && editor.bottomBar.nameButton.text == "drop", "끌어 놓은 파일을 같은 창에 엶")
        expect(app.editors.count == before && windows() == 1, "끌어 놓은 뒤에도 창 1개 (\(windows()))")
        EditorWindowController.replaceChoiceOverride = nil

        // 종료: 저장하지 않은 캡처(주석 없음)도 먼저 묻는다
        expect(editor.needsSavePrompt && !editor.isDirty, "주석 없는 캡처도 저장 전 상태")
        EditorWindowController.closeChoiceOverride = { .cancel }
        var c0 = EditorWindowController.closePromptCount
        expect(app.applicationShouldTerminate(NSApp) == .terminateCancel && EditorWindowController.closePromptCount == c0 + 1,
               "저장 안 한 캡처로 종료 → 확인 창, 취소하면 종료 안 함")
        expect(app.editors.count == before && windows() == 1, "종료 취소 뒤 창 그대로")

        // 주석이 있어도 묻는다
        canvas.addAnnotations([Annotation(shape: .rectangle(CGRect(x: 20, y: 20, width: 60, height: 40)), color: .red, width: 3)])
        c0 = EditorWindowController.closePromptCount
        expect(app.applicationShouldTerminate(NSApp) == .terminateCancel && EditorWindowController.closePromptCount == c0 + 1,
               "주석 있는 노트로 종료 → 확인 창")

        // 빈 캔버스는 묻지 않는다
        EditorWindowController.replaceChoiceOverride = { .discard }
        _ = app.openEditor(image: blank, pixelScale: 1, title: AppInfo.blankTitle, hasContent: false)
        EditorWindowController.replaceChoiceOverride = nil
        c0 = EditorWindowController.closePromptCount
        expect(!editor.needsSavePrompt && app.applicationShouldTerminate(NSApp) == .terminateNow
               && EditorWindowController.closePromptCount == c0, "빈 캔버스는 묻지 않고 종료")
        EditorWindowController.closeChoiceOverride = nil

        let alert = EditorWindowController.makeReplaceAlert()
        alert.beginSheetModal(for: window) { _ in }
        pump(0.6)
        expect(alert.buttons.map(\.title) == ["저장하고 바꾸기…", "지우고 바꾸기", "취소"], "확인 창 버튼 3개")
        snapshotWindow(window, "replace-alert")
        window.endSheet(alert.window)
        pump(0.3)
    }

    private func snapshotWindow(_ w: NSWindow, _ name: String) {
        step += 1
        w.displayIfNeeded()
        pump(0.15)
        let url = outDir.appendingPathComponent(String(format: "%02d-%@.png", step, name))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", String(w.windowNumber), url.path]
        try? p.run()
        p.waitUntilExit()
        print("  📷 \(url.lastPathComponent)")
    }

    private func finish(_ error: String?) {
        if let error { failures.append(error) }
        editor?.window?.isDocumentEdited = false
        print(failures.isEmpty ? "UI 시험 통과 (\(passes)건 확인)" : "UI 시험 실패 \(failures.count)건 (통과 \(passes)건): \(failures)")
        exit(failures.isEmpty ? 0 : 1)
    }
}
