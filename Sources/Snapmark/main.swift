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
            Annotation(shape: .text(CGPoint(x: w * 0.5, y: h * 0.52), "여기를 고쳐 주세요!", Palette.fontSizes[3] * scale), color: c[0], width: sw),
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
}

enum CommandLineFlag: String {
    case renderTest = "--render-test"
    case makeIcon = "--make-icon"
    case uiTest = "--ui-test"
}

let args = CommandLine.arguments
if args.count >= 4, let flag = CommandLineFlag(rawValue: args[1]) {
    switch flag {
    case .renderTest: exit(CommandLineMode.renderTest(input: args[2], output: args[3]))
    case .makeIcon: exit(CommandLineMode.makeIcon(output: args[2], size: Int(args[3]) ?? 1024))
    case .uiTest: break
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
