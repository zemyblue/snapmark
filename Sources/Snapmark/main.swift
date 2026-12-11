import AppKit

/// 명령줄 도구 모드. 화면 없이 그리기를 시험하고 아이콘을 만든다.
enum CommandLineMode {
    /// --render-test <입력.png> <출력.png>: 모든 주석 종류를 그려 저장한다.
    static func renderTest(input: String, output: String) -> Int32 {
        guard let (base, scale) = Renderer.load(url: URL(fileURLWithPath: input)) else {
            print("입력 이미지를 읽지 못함: \(input)"); return 1
        }
        let w = CGFloat(base.width), h = CGFloat(base.height)
        let c = Palette.colors
        let sw = Palette.strokeWidths[Palette.defaultSizeIndex] * scale
        func r(_ x: CGFloat, _ y: CGFloat, _ rw: CGFloat, _ rh: CGFloat) -> CGRect { CGRect(x: w * x, y: h * y, width: w * rw, height: h * rh) }
        let list: [Annotation] = [
            Annotation(shape: .pixelate(r(0.05, 0.05, 0.3, 0.25)), color: c[0], width: sw),
            Annotation(shape: .arrow(CGPoint(x: w * 0.45, y: h * 0.45), CGPoint(x: w * 0.2, y: h * 0.2)), color: c[0], width: sw),
            Annotation(shape: .rectangle(r(0.55, 0.08, 0.35, 0.2)), color: c[4], width: sw),
            Annotation(shape: .roundedRectangle(r(0.55, 0.35, 0.35, 0.15)), color: c[3], width: sw),
            Annotation(shape: .ellipse(r(0.08, 0.55, 0.25, 0.2)), color: c[5], width: sw),
            Annotation(shape: .line(CGPoint(x: w * 0.4, y: h * 0.9), CGPoint(x: w * 0.9, y: h * 0.6)), color: c[1], width: sw),
            Annotation(shape: .marker((0..<30).map { i in CGPoint(x: w * (0.4 + CGFloat(i) * 0.01), y: h * (0.75 + 0.05 * sin(CGFloat(i) / 3))) }), color: c[6], width: sw),
            Annotation(shape: .highlighter([CGPoint(x: w * 0.1, y: h * 0.85), CGPoint(x: w * 0.35, y: h * 0.85)]), color: c[2], width: sw),
            Annotation(shape: .text(CGPoint(x: w * 0.5, y: h * 0.52), "여기를 고쳐 주세요!", Palette.fontSizes[3] * scale, nil), color: c[0], width: sw),
            Annotation(shape: .stamp(.approved, CGPoint(x: w * 0.75, y: h * 0.85), Annotation.stampRadius(pixelScale: scale), nil), color: c[0], width: sw),
            Annotation(shape: .stamp(.question, CGPoint(x: w * 0.9, y: h * 0.7), Annotation.stampRadius(pixelScale: scale), CGPoint(x: w * 0.97, y: h * 0.8)), color: c[0], width: sw),
        ]
        let state = DocumentState(base: base, annotations: list)
        guard let out = Renderer.flatten(state, pixelScale: scale),
              let data = Renderer.data(out, format: .png, pixelScale: scale) else { print("그리기 실패"); return 1 }
        do { try data.write(to: URL(fileURLWithPath: output)) } catch { print("저장 실패: \(error)"); return 1 }

        // 모자이크 영역이 실제로 바뀌었는지 확인한다(원본이 새지 않게).
        let changed = regionDiffers(base, out, rect: r(0.05, 0.05, 0.3, 0.25).insetBy(dx: 20, dy: 20))
        let sizeOK = out.width == base.width && out.height == base.height
        print("입력 \(base.width)x\(base.height) 배율 \(scale) → 출력 \(out.width)x\(out.height) 크기유지=\(sizeOK) 모자이크변경=\(changed)")
        for f in ExportFormat.allCases {
            let n = Renderer.data(out, format: f, pixelScale: scale)?.count ?? 0
            print("내보내기 \(f.label): \(n) 바이트")
            if n == 0 { return 1 }
        }
        return sizeOK && changed ? 0 : 1
    }

    private static func regionDiffers(_ a: CGImage, _ b: CGImage, rect: CGRect) -> Bool {
        guard let ra = rgba(a), let rb = rgba(b) else { return false }
        var diff = 0, total = 0
        let x0 = max(0, Int(rect.minX)), x1 = min(a.width, Int(rect.maxX))
        let y0 = max(0, Int(rect.minY)), y1 = min(a.height, Int(rect.maxY))
        guard x1 > x0, y1 > y0 else { return false }
        for y in stride(from: y0, to: y1, by: 3) {
            for x in stride(from: x0, to: x1, by: 3) {
                let i = (y * a.width + x) * 4
                total += 1
                if abs(Int(ra[i]) - Int(rb[i])) + abs(Int(ra[i + 1]) - Int(rb[i + 1])) + abs(Int(ra[i + 2]) - Int(rb[i + 2])) > 12 { diff += 1 }
            }
        }
        return total > 0 && Double(diff) / Double(total) > 0.05
    }

    private static func rgba(_ img: CGImage) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: img.width * img.height * 4)
        guard let ctx = CGContext(data: &buf, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                  space: Renderer.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return buf
    }

    /// --make-icon <출력.png> <크기>: 앱 아이콘을 코드로 그린다.
    /// --update-test <앱 묶음> <기대 버전>: SNAPMARK_UPDATE_FEED 의 릴리즈로 그 앱을 바꿔 넣고(다시 열지 않음) 버전을 확인한다.
    static func updateTest(target: String, expect: String) -> Int32 {
        let app = URL(fileURLWithPath: target)
        guard let current = AppVersion.of(bundleAt: app), let expected = AppVersion(expect) else { print("버전을 읽지 못함"); return 1 }
        do {
            guard let info = try UpdateEngine.latestRelease() else { print("릴리즈 없음(초안·미리 보기)"); return 1 }
            print("지금 \(current), 최신 \(info.version), SHA-256 \(info.sha256 == nil ? "없음" : "있음")")
            guard current < info.version else { print("새 버전 없음"); return info.version == expected ? 0 : 1 }
            let staged = try UpdateEngine.download(info)
            print("받아서 확인함: \(staged.path)")
            guard UpdateEngine.canReplace(app) else { print("바꿔 넣을 수 없음"); return 1 }
            // 앱 대신 잠깐 도는 프로세스가 끝나기를 기다렸다가 바꾼다.
            let waiter = Process()
            waiter.executableURL = URL(fileURLWithPath: "/bin/sleep")
            waiter.arguments = ["1"]
            try waiter.run()
            let swap = try UpdateEngine.launchSwap(pid: waiter.processIdentifier, staged: staged, target: app, relaunch: false)
            swap.waitUntilExit()
            let after = AppVersion.of(bundleAt: app)
            print("바꾼 뒤 \(after?.description ?? "없음"), 임시 폴더 남음: \(FileManager.default.fileExists(atPath: staged.path))")
            return after == expected ? 0 : 1
        } catch {
            print("실패: \(error.localizedDescription)")
            return 1
        }
    }

    static func makeIcon(output: String, size: Int) -> Int32 {
        guard let ctx = Renderer.makeContext(width: size, height: size) else { return 1 }
        let s = CGFloat(size)
        ctx.translateBy(x: 0, y: s)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)

        let inset = s * 0.09
        let body = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
        let bodyPath = NSBezierPath(roundedRect: body, xRadius: s * 0.2, yRadius: s * 0.2)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = s * 0.03
        shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
        shadow.set()
        NSGradient(colors: [NSColor(srgbRed: 0.10, green: 0.74, blue: 0.70, alpha: 1),
                            NSColor(srgbRed: 0.12, green: 0.36, blue: 0.86, alpha: 1)])!
            .draw(in: bodyPath, angle: 60)
        NSGraphicsContext.restoreGraphicsState()

        // 사진 조각
        let photo = CGRect(x: s * 0.24, y: s * 0.26, width: s * 0.46, height: s * 0.36)
        let photoPath = NSBezierPath(roundedRect: photo, xRadius: s * 0.03, yRadius: s * 0.03)
        NSColor.white.withAlphaComponent(0.95).setFill()
        photoPath.fill()
        let hill = NSBezierPath()
        hill.move(to: CGPoint(x: photo.minX + s * 0.02, y: photo.maxY - s * 0.03))
        hill.line(to: CGPoint(x: photo.minX + s * 0.15, y: photo.minY + s * 0.17))
        hill.line(to: CGPoint(x: photo.minX + s * 0.25, y: photo.maxY - s * 0.10))
        hill.line(to: CGPoint(x: photo.minX + s * 0.32, y: photo.minY + s * 0.21))
        hill.line(to: CGPoint(x: photo.maxX - s * 0.02, y: photo.maxY - s * 0.03))
        hill.close()
        NSColor(srgbRed: 0.55, green: 0.80, blue: 0.95, alpha: 1).setFill()
        hill.fill()
        NSColor(srgbRed: 1.0, green: 0.80, blue: 0.25, alpha: 1).setFill()
        NSBezierPath(ovalIn: CGRect(x: photo.maxX - s * 0.12, y: photo.minY + s * 0.05, width: s * 0.06, height: s * 0.06)).fill()

        // 굵어지는 화살표
        let arrow = Annotation(shape: .arrow(CGPoint(x: s * 0.80, y: s * 0.80), CGPoint(x: s * 0.50, y: s * 0.48)),
                               color: NSColor(srgbRed: 0.96, green: 0.22, blue: 0.36, alpha: 1), width: s * 0.045)
        arrow.draw(pixelated: nil, imageSize: CGSize(width: s, height: s), pixelScale: s / 256)

        NSGraphicsContext.restoreGraphicsState()
        guard let img = ctx.makeImage(), let data = Renderer.data(img, format: .png, pixelScale: 1) else { return 1 }
        do { try data.write(to: URL(fileURLWithPath: output)); return 0 } catch { return 1 }
    }

    /// --make-sample <출력.png> <가로 픽셀>: 시험·스크린샷용 가짜 화면을 그린다.
    /// 실제 화면을 찍으면 작업 중인 내용이 드러나므로, 글자 없이 막대와 도형만 있는 화면을 쓴다.
    static func makeSample(output: String, width: Int) -> Int32 {
        let w = max(width, 400), h = w * 1964 / 3024
        guard let ctx = Renderer.makeContext(width: w, height: h) else { return 1 }
        let W = CGFloat(w), H = CGFloat(h), u = W / 1512
        ctx.translateBy(x: 0, y: H)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
        func box(_ r: CGRect, _ col: NSColor, _ rad: CGFloat = 0) {
            col.setFill(); NSBezierPath(roundedRect: r, xRadius: rad * u, yRadius: rad * u).fill()
        }
        func R(_ x: CGFloat, _ y: CGFloat, _ ww: CGFloat, _ hh: CGFloat) -> CGRect { CGRect(x: x * u, y: y * u, width: ww * u, height: hh * u) }

        // 바탕화면과 메뉴 막대
        NSGradient(colors: [c(0.98, 0.62, 0.45), c(0.55, 0.36, 0.78), c(0.18, 0.30, 0.62)])!
            .draw(in: CGRect(x: 0, y: 0, width: W, height: H), angle: -70)
        box(R(0, 0, 1512, 24), c(1, 1, 1, 0.35))
        for (i, ww) in [40, 56, 48, 44].enumerated() { box(R(52 + CGFloat(i) * 72, 8, CGFloat(ww), 8), c(0.15, 0.15, 0.2, 0.55), 4) }

        // 창 하나: 제목 막대, 옆 목록, 본문
        let win = R(150, 90, 1000, 640)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowColor = c(0, 0, 0, 0.35); sh.shadowBlurRadius = 30 * u; sh.shadowOffset = NSSize(width: 0, height: -10 * u); sh.set()
        box(win, c(0.97, 0.97, 0.98), 12)
        NSGraphicsContext.restoreGraphicsState()
        box(R(150, 90, 1000, 44), c(0.92, 0.92, 0.94), 12)
        box(R(150, 120, 1000, 14), c(0.92, 0.92, 0.94))
        for (i, col) in [c(1, 0.37, 0.34), c(1, 0.74, 0.18), c(0.16, 0.79, 0.25)].enumerated() {
            col.setFill(); NSBezierPath(ovalIn: R(168 + CGFloat(i) * 20, 106, 12, 12)).fill()
        }
        box(R(520, 106, 260, 12), c(0.6, 0.6, 0.65, 0.6), 6)
        box(R(150, 134, 230, 596), c(0.93, 0.94, 0.96))
        for i in 0..<9 {
            let y = 160 + CGFloat(i) * 40
            if i == 2 { box(R(162, y - 8, 206, 30), c(0.25, 0.48, 0.95, 0.9), 6) }
            box(R(178, y, 18, 14), i == 2 ? c(1, 1, 1) : c(0.45, 0.55, 0.75), 3)
            box(R(206, y + 2, CGFloat([120, 90, 140, 100, 80, 130, 110, 70, 95][i]), 10), i == 2 ? c(1, 1, 1, 0.9) : c(0.55, 0.57, 0.62, 0.7), 5)
        }
        // 본문: 제목, 글 줄, 그림 카드 세 장, 그래프
        box(R(410, 166, 300, 22), c(0.2, 0.22, 0.28), 6)
        for i in 0..<4 { box(R(410, 206 + CGFloat(i) * 22, CGFloat([680, 640, 700, 420][i]), 10), c(0.62, 0.64, 0.68, 0.8), 5) }
        let cards: [(NSColor, NSColor)] = [(c(0.55, 0.80, 0.95), c(0.30, 0.62, 0.40)), (c(1.0, 0.85, 0.55), c(0.92, 0.45, 0.30)), (c(0.80, 0.75, 0.98), c(0.40, 0.35, 0.80))]
        for (i, (sky, hill)) in cards.enumerated() {
            let r = R(410 + CGFloat(i) * 240, 320, 220, 150)
            box(r, sky, 10)
            let p = NSBezierPath()
            p.move(to: CGPoint(x: r.minX, y: r.maxY)); p.line(to: CGPoint(x: r.minX + r.width * 0.35, y: r.minY + r.height * 0.45))
            p.line(to: CGPoint(x: r.minX + r.width * 0.6, y: r.minY + r.height * 0.7)); p.line(to: CGPoint(x: r.minX + r.width * 0.8, y: r.minY + r.height * 0.5))
            p.line(to: CGPoint(x: r.maxX, y: r.maxY)); p.close()
            NSGraphicsContext.saveGraphicsState(); NSBezierPath(roundedRect: r, xRadius: 10 * u, yRadius: 10 * u).addClip(); hill.setFill(); p.fill(); NSGraphicsContext.restoreGraphicsState()
            c(1, 1, 1, 0.9).setFill(); NSBezierPath(ovalIn: CGRect(x: r.maxX - 50 * u, y: r.minY + 20 * u, width: 26 * u, height: 26 * u)).fill()
            box(R(410 + CGFloat(i) * 240, 482, 150, 10), c(0.55, 0.57, 0.62, 0.7), 5)
        }
        for i in 0..<12 {
            let hh = CGFloat([60, 90, 75, 120, 100, 140, 110, 160, 130, 150, 170, 145][i])
            box(R(410 + CGFloat(i) * 56, 700 - hh, 36, hh), c(0.25, 0.48, 0.95, 0.35 + CGFloat(i) * 0.05), 4)
        }

        // 아래 독
        box(R(456, 890, 600, 64), c(1, 1, 1, 0.35), 18)
        let dock = [c(0.25, 0.48, 0.95), c(0.95, 0.35, 0.40), c(0.20, 0.75, 0.50), c(1.0, 0.70, 0.20), c(0.55, 0.40, 0.90), c(0.20, 0.70, 0.85), c(0.95, 0.55, 0.25), c(0.45, 0.45, 0.50)]
        for (i, col) in dock.enumerated() { box(R(476 + CGFloat(i) * 72, 898, 48, 48), col, 12) }

        NSGraphicsContext.restoreGraphicsState()
        guard let img = ctx.makeImage(), let data = Renderer.data(img, format: .png, pixelScale: 1) else { return 1 }
        do { try data.write(to: URL(fileURLWithPath: output)); return 0 } catch { return 1 }
    }
}

enum CommandLineFlag: String {
    case renderTest = "--render-test"
    case makeIcon = "--make-icon"
    case makeSample = "--make-sample"
    case uiTest = "--ui-test"
    case updateTest = "--update-test"
}

let args = CommandLine.arguments
if args.count >= 4, let flag = CommandLineFlag(rawValue: args[1]) {
    switch flag {
    case .renderTest: exit(CommandLineMode.renderTest(input: args[2], output: args[3]))
    case .makeIcon: exit(CommandLineMode.makeIcon(output: args[2], size: Int(args[3]) ?? 1024))
    case .makeSample: exit(CommandLineMode.makeSample(output: args[2], width: Int(args[3]) ?? 3024))
    case .uiTest: break
    case .updateTest: exit(CommandLineMode.updateTest(target: args[2], expect: args[3]))
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
if args.count >= 4, CommandLineFlag(rawValue: args[1]) == .uiTest {
    delegate.uiTestArguments = (args[2], args[3])
}
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
