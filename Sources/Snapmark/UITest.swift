import AppKit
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
        if let path = a.selectionPath { let b = path.bounds; r = r.union(CGRect(p1: canvas.toView(b.origin), p2: canvas.toView(CGPoint(x: b.maxX, y: b.maxY)))) }
        let w = frameInWindow(canvas)
        let crop = r.insetBy(dx: -40, dy: -40).offsetBy(dx: w.minX, dy: w.minY)
        print("     자르기 \(Int(crop.minX)) \(Int(crop.minY)) \(Int(crop.width)) \(Int(crop.height))")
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
        expect(frameInWindow(column.colorButton).minY - arrowF.minY == 266, "색 버튼 위치(구분선 아래)")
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
        let st = place(.stamp(.approved, pt(0.34, 0.34), r0s, pt(0.40, 0.42)))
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

        key("z", code: 6, flags: .command)
        for _ in 0..<16 where count() > n53 { key("z", code: 6, flags: .command) }
        expect(count() == n53, "손잡이 시험 되돌리기")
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

        finish(nil)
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
