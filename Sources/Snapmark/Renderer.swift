import AppKit
import CoreImage
import ImageIO
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers

/// 편집 중인 문서의 상태. 되돌리기 단위이기도 하다.
struct DocumentState {
    var base: CGImage
    var annotations: [Annotation]
}

enum Renderer {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let ciContext = CIContext(options: [.workingColorSpace: colorSpace])

    /// 전체 이미지를 모자이크한 사본. 모자이크 영역은 이 사본을 잘라 그린다.
    /// 칸 크기는 pt 기준(MosaicStyle.blockPoints × pixelScale)이라 그림 크기와 상관없이 같고, 격자는 그림 왼쪽 위(0,0)에 맞춘다.
    /// 칸은 그 안 모든 픽셀의 평균 색으로 채운다(Skitch 와 같다). 가장자리의 덜 찬 칸은 안에 있는 픽셀만 평균한다.
    /// CIPixellate 는 칸 가운데 한 점 색을 써서 글자 위에서 흰 칸이 띄엄띄엄 튀므로 쓰지 않는다.
    static func pixelated(_ base: CGImage, pixelScale: CGFloat) -> CGImage? {
        let w = base.width, h = base.height
        let b = Int(MosaicStyle.blockPixels(pixelScale: pixelScale))
        guard w > 0, h > 0, let ctx = makeContext(width: w, height: h), let data = ctx.data else { return nil }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
        let rowBytes = ctx.bytesPerRow
        let px = data.bindMemory(to: UInt8.self, capacity: rowBytes * h)
        let cols = (w + b - 1) / b
        var sums = [UInt32](repeating: 0, count: cols * 4)
        sums.withUnsafeMutableBufferPointer { sum in
            var y0 = 0
            while y0 < h {
                let y1 = min(h, y0 + b)
                for i in 0..<sum.count { sum[i] = 0 }
                // 칸 줄 합계(메모리 첫 줄이 그림 위쪽)
                for y in y0..<y1 {
                    let row = px + y * rowBytes
                    for c in 0..<cols {
                        let x1 = min(w, (c + 1) * b)
                        var r: UInt32 = 0, g: UInt32 = 0, bl: UInt32 = 0, a: UInt32 = 0
                        var p = row + c * b * 4
                        for _ in (c * b)..<x1 {
                            r &+= UInt32(p[0]); g &+= UInt32(p[1]); bl &+= UInt32(p[2]); a &+= UInt32(p[3])
                            p += 4
                        }
                        sum[c * 4] &+= r; sum[c * 4 + 1] &+= g; sum[c * 4 + 2] &+= bl; sum[c * 4 + 3] &+= a
                    }
                }
                // 평균으로 칸 채우기(반올림)
                for c in 0..<cols {
                    let x0 = c * b, x1 = min(w, x0 + b)
                    let n = UInt32((x1 - x0) * (y1 - y0)), half = n / 2
                    let v = (UInt8((sum[c * 4] + half) / n), UInt8((sum[c * 4 + 1] + half) / n),
                             UInt8((sum[c * 4 + 2] + half) / n), UInt8((sum[c * 4 + 3] + half) / n))
                    for y in y0..<y1 {
                        var p = px + y * rowBytes + x0 * 4
                        for _ in x0..<x1 { p[0] = v.0; p[1] = v.1; p[2] = v.2; p[3] = v.3; p += 4 }
                    }
                }
                y0 = y1
            }
        }
        return ctx.makeImage()
    }

    static func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// 뒤집힌 현재 그래픽 문맥에 바탕 이미지와 주석을 픽셀 좌표로 그린다.
    /// - selectedID: 고른 주석(화면에서만). 그 화살표는 그림자 없이 그린다.
    /// - editingStampID: 글을 고치는 중인 스탬프(띠의 글은 입력 칸이 대신 보여 준다).
    static func drawDocument(_ state: DocumentState, pixelated: CGImage?, pixelScale: CGFloat, selectedID: UUID? = nil, editingStampID: UUID? = nil) {
        let size = CGSize(width: state.base.width, height: state.base.height)
        NSImage(cgImage: state.base, size: size).draw(in: CGRect(origin: .zero, size: size), from: .zero,
                                                       operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let pix = pixelated.map { NSImage(cgImage: $0, size: size) }
        for a in state.annotations {
            a.draw(pixelated: pix, imageSize: size, pixelScale: pixelScale, shadow: a.id != selectedID, stampTextVisible: a.id != editingStampID)
        }
    }

    /// 주석을 합친 최종 이미지(원래 픽셀 크기 그대로).
    static func flatten(_ state: DocumentState, pixelScale: CGFloat) -> CGImage? {
        let w = state.base.width, h = state.base.height
        guard let ctx = makeContext(width: w, height: h) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        let needsPixelate = state.annotations.contains { if case .pixelate = $0.shape { return true }; return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        drawDocument(state, pixelated: needsPixelate ? pixelated(state.base, pixelScale: pixelScale) : nil, pixelScale: pixelScale)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    // MARK: 이미지 변형

    static func cropped(_ image: CGImage, to rect: CGRect) -> CGImage? {
        image.cropping(to: rect.integral)
    }

    static func resized(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let w = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let h = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let ctx = makeContext(width: w, height: h) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// 둘레에 여백(픽셀)을 더한 이미지. insets 의 top 은 이미지 위쪽.
    static func expanded(_ image: CGImage, insets: NSEdgeInsets, color: NSColor = .white) -> CGImage? {
        let l = Int(insets.left), r = Int(insets.right), t = Int(insets.top), b = Int(insets.bottom)
        let w = image.width + l + r, h = image.height + t + b
        guard let ctx = makeContext(width: w, height: h) else { return nil }
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // CGContext 는 아래가 원점이라 위 여백은 b 쪽 반대.
        ctx.draw(image, in: CGRect(x: l, y: b, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    /// 좌우 대칭.
    static func flippedHorizontally(_ image: CGImage) -> CGImage? {
        guard let ctx = makeContext(width: image.width, height: image.height) else { return nil }
        ctx.translateBy(x: CGFloat(image.width), y: 0)
        ctx.scaleBy(x: -1, y: 1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    /// 90도 회전.
    static func rotated(_ image: CGImage, clockwise: Bool) -> CGImage? {
        let w = image.height, h = image.width
        guard let ctx = makeContext(width: w, height: h) else { return nil }
        // 아래가 원점인 좌표계: 시계 방향(화면 기준)은 수학적으로 -90도.
        if clockwise {
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.rotate(by: -.pi / 2)
        } else {
            ctx.translateBy(x: CGFloat(w), y: 0)
            ctx.rotate(by: .pi / 2)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    // MARK: 내보내기

    static func data(_ image: CGImage, format: ExportFormat, pixelScale: CGFloat) -> Data? {
        let pointSize = NSSize(width: CGFloat(image.width) / pixelScale, height: CGFloat(image.height) / pixelScale)
        switch format {
        case .png, .jpeg, .tiff:
            let rep = NSBitmapImageRep(cgImage: image)
            rep.size = pointSize
            switch format {
            case .png: return rep.representation(using: .png, properties: [:])
            case .jpeg: return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
            default: return rep.representation(using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue])
            }
        case .heic:
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.heic.identifier as CFString, 1, nil) else { return nil }
            let dpi = 72 * pixelScale
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9,
                                                     kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
            return CGImageDestinationFinalize(dest) ? data as Data : nil
        case .pdf:
            let data = NSMutableData()
            var box = CGRect(origin: .zero, size: pointSize)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                  let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
            ctx.beginPDFPage(nil)
            ctx.draw(image, in: box)
            ctx.endPDFPage()
            ctx.closePDF()
            return data as Data
        }
    }

    /// 흰 빈 캔버스.
    static func blank(width: Int, height: Int) -> CGImage? {
        guard let ctx = makeContext(width: width, height: height) else { return nil }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// 파일에서 이미지와 배율(1포인트당 픽셀)을 읽는다.
    static func load(url: URL) -> (CGImage, CGFloat)? {
        guard let image = NSImage(contentsOf: url) else { return nil }
        return load(nsImage: image)
    }

    static func load(nsImage image: NSImage) -> (CGImage, CGFloat)? {
        let bitmapRep = image.representations.filter { $0.pixelsWide > 0 }.max { $0.pixelsWide < $1.pixelsWide }
        guard let rep = bitmapRep, rep.size.width > 0 else {
            // PDF 같은 벡터 이미지는 레티나 선명도(2배)로 그려 둔다.
            return rasterize(image, scale: 2)
        }
        var rect = CGRect(origin: .zero, size: rep.size)
        guard let cg = rep.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let scale = max(1, min((CGFloat(cg.width) / rep.size.width).rounded(), 4))
        // 그리기 편하도록 sRGB 8비트로 맞춘다.
        guard let ctx = makeContext(width: cg.width, height: cg.height) else { return (cg, scale) }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return (ctx.makeImage() ?? cg, scale)
    }

    private static func rasterize(_ image: NSImage, scale: CGFloat) -> (CGImage, CGFloat)? {
        let w = Int((image.size.width * scale).rounded()), h = Int((image.size.height * scale).rounded())
        guard w > 0, h > 0, let ctx = makeContext(width: w, height: h) else { return nil }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        return (cg, scale)
    }
}

/// 모자이크 칸. Skitch 사용자 화면에서 잰 값: 칸 16px, 같은 화면의 스탬프 바깥 반지름 54px(= 29pt)
/// → 칸 ≈ 8.6pt. 칸 경계는 딱 끊기고 칸 안은 한 색(흐림 번짐 없음).
enum MosaicStyle {
    static let blockPoints: CGFloat = 8.6

    static func blockPixels(pixelScale: CGFloat) -> CGFloat { max(2, (blockPoints * pixelScale).rounded()) }
}
