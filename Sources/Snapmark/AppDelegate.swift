import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private(set) var editors: [EditorWindowController] = []
    private var statusItem: NSStatusItem?
    private var openedFilesAtLaunch = false
    var uiTestArguments: (String, String)?
    private var uiTestRunner: UITestRunner?
    private let shareMenu = NSMenu(title: "공유")

    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: DefaultsKey.registrationDefaults)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.mainMenu = buildMainMenu()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let cmd = CaptureCommand.matching(keyCode: Int(e.keyCode), flags: e.modifierFlags) else { return e }
            self.perform(cmd)
            return nil
        }
    }

    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let (image, out) = uiTestArguments {
            uiTestRunner = UITestRunner(image: image, outDir: out, app: self)
            uiTestRunner?.start()
            return
        }
        setUpStatusItem()
        Updater.shared.start()
        let failed = CaptureMode.allCases.filter { mode in
            !HotKeyCenter.shared.register(id: UInt32(mode.rawValue + 1), keyCode: mode.hotKeyCode,
                                          modifiers: CaptureMode.hotKeyModifiers) { [weak self] in self?.capture(mode) }
        }
        if !failed.isEmpty {
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "일부 캡처 단축키를 쓸 수 없습니다"
                alert.informativeText = failed.map { "⌃⇧\($0.menuKeyEquivalent)  \($0.label)" }.joined(separator: "\n")
                    + "\n\n다른 앱이 같은 단축키를 쓰고 있습니다. 메뉴 막대 아이콘에서 캡처하세요."
                alert.runModal()
            }
        }
        // Skitch 처럼 처음에는 빈 캔버스 노트를 연다.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.openedFilesAtLaunch, self.editors.isEmpty else { return }
            self.newBlankCanvas(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if let e = editors.last { e.window?.makeKeyAndOrderFront(nil) } else { newBlankCanvas(nil) }
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        openedFilesAtLaunch = true
        // 창은 하나만 쓰므로 첫 이미지만 연다.
        urls.first.map { openImage(url: $0) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Updater.shared.applicationWillTerminate()
    }

    @objc func checkForUpdates(_ sender: Any?) { Updater.shared.check(userInitiated: true) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        editors.forEach { $0.canvas.finishTextEditing() }
        for e in editors where e.needsSavePrompt {
            e.window?.makeKeyAndOrderFront(nil)
            guard e.windowShouldClose(e.window!) else { return .terminateCancel }
            e.window?.isDocumentEdited = false
        }
        return .terminateNow
    }

    // MARK: 캡처와 열기

    @objc func captureArea(_ sender: Any?) { capture(.area) }
    @objc func captureFullScreen(_ sender: Any?) { capture(.fullScreen) }
    @objc func captureTimed(_ sender: Any?) { capture(.timedFullScreen) }

    func capture(_ mode: CaptureMode) {
        switch mode {
        case .area: startAreaCapture()
        case .fullScreen: runCapture(arguments: mode.screencaptureArguments)
        case .timedFullScreen: startCountdown { [weak self] in self?.runCapture(arguments: CaptureMode.fullScreen.screencaptureArguments) }
        }
    }

    /// 영역 캡처 화면을 띄운다(⌃⇧5, 위 막대 "화면 캡처", 캡처 메뉴).
    func startAreaCapture() {
        guard CountdownController.current == nil else { return }
        AreaCaptureController.begin { [weak self] result in
            guard let self else { return }
            switch result {
            case .cancelled: break
            case let .area(r): self.grab(r)
            case let .fullScreen(r): self.grab(r, remember: false)
            case let .timedArea(r): self.startCountdown { [weak self] in self?.grab(r, delay: 0) }
            }
        }
    }

    private func startCountdown(_ then: @escaping () -> Void) {
        guard AreaCaptureController.current == nil else { return }
        CountdownController.start(seconds: CaptureMode.timerSeconds, completion: then)
    }

    /// 오버레이를 내린 뒤 그 영역(전역 좌표)을 레티나 픽셀 그대로 찍는다.
    private func grab(_ cocoaRect: CGRect, remember: Bool = true, delay: TimeInterval = CaptureOverlayLayout.grabDelay) {
        let r = AreaCaptureController.screencaptureRect(cocoaRect)
        if remember { Capture.lastArea = r }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.runCapture(arguments: ["-x", "-R", Capture.rectArgument(r)])
        }
    }

    /// 앱 안 "캡처" 메뉴.
    @objc func captureCommand(_ sender: NSMenuItem) {
        guard let cmd = CaptureCommand(rawValue: sender.tag) else { return }
        perform(cmd)
    }

    func perform(_ cmd: CaptureCommand) {
        switch cmd {
        case .crosshair: capture(.area)
        case .previousArea:
            if let r = Capture.lastArea { runCapture(arguments: ["-x", "-R", Capture.rectArgument(r)]) } else { capture(.area) }
        case .timedCrosshair: capture(.timedFullScreen)
        case .fullScreen: capture(.fullScreen)
        case .window: runCapture(arguments: ["-i", "-W", "-x"])
        }
    }

    private func runCapture(arguments: [String]) {
        Capture.run(arguments: arguments) { [weak self] url in
            guard let self, let url else { return }
            self.openImage(url: url, title: Capture.timestampTitle())
            try? FileManager.default.removeItem(at: url)
        }
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .pdf]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        panel.url.map { openImage(url: $0) }
    }

    @objc func newFromClipboard(_ sender: Any?) {
        guard let image = NSImage(pasteboard: NSPasteboard.general), let (cg, scale) = Renderer.load(nsImage: image) else {
            NSSound.beep(); return
        }
        openEditor(image: cg, pixelScale: scale, title: Capture.timestampTitle(prefix: "붙여넣은 이미지"))
    }

    @objc func paste(_ sender: Any?) { newFromClipboard(sender) }

    /// 새 창 ⌘N: 기본 창의 캔버스 크기만 한 흰 캔버스.
    @objc func newBlankCanvas(_ sender: Any?) {
        let w = Int(WindowLayout.defaultSize.width - ColumnLayout.width - WindowLayout.canvasRightInset)
        let h = Int(WindowLayout.defaultSize.height - WindowLayout.topChrome - WindowLayout.bottomBarHeight)
        guard let img = Renderer.blank(width: w, height: h) else { return }
        openEditor(image: img, pixelScale: 1, title: AppInfo.blankTitle, hasContent: false)
    }

    func openImage(url: URL, title: String? = nil) {
        guard let (cg, scale) = Renderer.load(url: url) else {
            let alert = NSAlert()
            alert.messageText = "이미지를 열 수 없습니다"
            alert.informativeText = url.lastPathComponent
            alert.runModal()
            return
        }
        openEditor(image: cg, pixelScale: scale, title: title ?? url.deletingPathExtension().lastPathComponent)
    }

    /// 편집 창은 하나만 쓴다. 창이 있으면 그 창에 이미지를 바꿔 넣고(잃을 내용이 있으면 먼저 묻는다), 없을 때만 새로 만든다.
    @discardableResult
    func openEditor(image: CGImage, pixelScale: CGFloat, title: String, hasContent: Bool = true) -> EditorWindowController {
        if let current = (NSApp.keyWindow?.windowController as? EditorWindowController) ?? editors.last {
            if current.replace(image: image, pixelScale: pixelScale, title: title, hasContent: hasContent) {
                current.window?.deminiaturize(nil)
                current.window?.makeKeyAndOrderFront(nil)
                current.window?.makeFirstResponder(current.canvas)
                NSApp.activate(ignoringOtherApps: true)
            }
            return current
        }
        let editor = EditorWindowController(image: image, pixelScale: pixelScale, title: title)
        editor.hasUnkeptContent = hasContent
        editor.onClose = { [weak self] e in self?.editors.removeAll { $0 === e } }
        editor.onOpenImage = { [weak self] url in self?.openImage(url: url) }
        editors.append(editor)
        editor.showWindow(nil)
        editor.window?.makeKeyAndOrderFront(nil)
        editor.window?.makeFirstResponder(editor.canvas)
        NSApp.activate(ignoringOtherApps: true)
        return editor
    }

    @objc func closeAllEditors(_ sender: Any?) {
        for e in editors { e.window?.performClose(nil) }
    }

    @objc func showHelp(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "\(AppInfo.displayName) 사용 안내"
        alert.informativeText = """
        • 화면 캡처: ⌃⇧5 영역·창, ⌃⇧6 전체 화면, ⌃⇧7 시간 예약(어느 앱에서나)
        • 왼쪽 도구 열에서 도구를 고르고 이미지 위에 끌어 그립니다.
        • 이미 고른 묶음 도구(◢)나 색·크기를 다시 누르면 하위 도구가 나옵니다.
        • 아래 가운데 탭을 끌어 파인더나 다른 앱에 놓으면 이미지가 들어갑니다.
        • 그린 주석은 클릭해서 옮기고 Delete 로 지웁니다.
        """
        alert.runModal()
    }

    @objc func showPreferences(_ sender: Any?) {
        PreferencesWindowController.shared.showWindow(nil)
        PreferencesWindowController.shared.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: 상태 막대 메뉴

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "pencil.and.outline", accessibilityDescription: AppInfo.displayName)
        let menu = NSMenu()
        for mode in CaptureMode.allCases { menu.addItem(globalCaptureItem(mode)) }
        menu.addItem(.separator())
        menu.addItem(withTitle: "이미지 열기…", action: #selector(openDocument(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "클립보드 이미지로 새로 만들기", action: #selector(newFromClipboard(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "새 빈 캔버스", action: #selector(newBlankCanvas(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let login = menu.addItem(withTitle: "로그인 시 자동 실행", action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        login.target = self
        launchAtLoginItem = login
        menu.addItem(withTitle: "업데이트 확인…", action: #selector(checkForUpdates(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "\(AppInfo.displayName) 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    private var launchAtLoginItem: NSMenuItem?

    func menuWillOpen(_ menu: NSMenu) {
        launchAtLoginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === shareMenu else { return }
        menu.removeAllItems()
        // 앞에 있는 편집 창의 이미지를 파일로 만들어 시스템 공유 메뉴를 받는다.
        if let editor = NSApp.mainWindow?.windowController as? EditorWindowController, let url = editor.shareFileURL() {
            let standard = NSSharingServicePicker(items: [url]).standardShareMenuItem
            if let sub = standard.submenu {
                for item in sub.items { sub.removeItem(item); menu.addItem(item) }
            } else {
                menu.addItem(standard)
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "데스크탑 그림 설정", action: #selector(EditorWindowController.setDesktopPicture(_:)), keyEquivalent: "")
    }

    @objc func toggleLaunchAtLogin(_ sender: Any?) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.informativeText = "앱을 응용 프로그램 폴더에 둔 뒤 다시 시도하세요."
            alert.runModal()
        }
    }

    /// 상태 막대에는 전역 단축키(⌃⇧5/6/7)를 적는다.
    private func globalCaptureItem(_ mode: CaptureMode) -> NSMenuItem {
        let action: Selector
        switch mode {
        case .area: action = #selector(captureArea(_:))
        case .fullScreen: action = #selector(captureFullScreen(_:))
        case .timedFullScreen: action = #selector(captureTimed(_:))
        }
        let item = NSMenuItem(title: mode.label, action: action, keyEquivalent: mode.menuKeyEquivalent)
        item.keyEquivalentModifierMask = CaptureMode.menuModifiers
        item.target = self
        return item
    }

    // MARK: 주 메뉴 (Skitch 와 같은 구성)

    private func buildMainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
                 _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil, tag: Int = 0) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = target
            item.tag = tag
            return item
        }

        let appMenu = NSMenu()
        _ = add(appMenu, "\(AppInfo.displayName) 정보", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        _ = add(appMenu, "업데이트 확인…", #selector(checkForUpdates(_:)), target: self)
        appMenu.addItem(.separator())
        _ = add(appMenu, "설정…", #selector(showPreferences(_:)), ",", target: self)
        appMenu.addItem(.separator())
        _ = add(appMenu, "\(AppInfo.displayName) 숨기기", #selector(NSApplication.hide(_:)), "h")
        _ = add(appMenu, "기타 숨기기", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        _ = add(appMenu, "모두 표시", #selector(NSApplication.unhideAllApplications(_:)))
        appMenu.addItem(.separator())
        _ = add(appMenu, "\(AppInfo.displayName) 종료", #selector(NSApplication.terminate(_:)), "q")
        main.addItem(submenu: appMenu, title: AppInfo.displayName)

        let file = NSMenu(title: "파일")
        _ = add(file, "새 창", #selector(newBlankCanvas(_:)), "n", target: self)
        _ = add(file, "열기…", #selector(openDocument(_:)), "o", target: self)
        file.addItem(.separator())
        _ = add(file, "내보내기…", #selector(EditorWindowController.exportDocument(_:)), "e")
        file.addItem(.separator())
        _ = add(file, "닫기", #selector(NSWindow.performClose(_:)), "w")
        _ = add(file, "모두 닫기", #selector(closeAllEditors(_:)), "w", [.command, .option], target: self)
        _ = add(file, "저장", #selector(EditorWindowController.saveDocument(_:)), "s")
        file.addItem(.separator())
        _ = add(file, "페이지 설정…", #selector(NSApplication.runPageLayout(_:)), "p", [.command, .shift])
        _ = add(file, "인쇄…", #selector(EditorWindowController.printDocument(_:)), "p")
        main.addItem(submenu: file, title: "파일")

        let edit = NSMenu(title: "편집")
        _ = add(edit, "실행 취소", #selector(EditorWindowController.undoEdit(_:)), "z")
        _ = add(edit, "실행 복귀", #selector(EditorWindowController.redoEdit(_:)), "Z", [.command, .shift])
        edit.addItem(.separator())
        _ = add(edit, "잘라내기", #selector(NSText.cut(_:)), "x")
        _ = add(edit, "복사", #selector(NSText.copy(_:)), "c")
        _ = add(edit, "이미지 복사", #selector(EditorWindowController.copyImage(_:)), "c", [.command, .shift])
        _ = add(edit, "붙여넣기", #selector(NSText.paste(_:)), "v")
        _ = add(edit, "삭제", #selector(EditorWindowController.delete(_:)), "")
        _ = add(edit, "모두 선택", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        _ = add(edit, "모든 주석 지우기", #selector(EditorWindowController.clearAllAnnotations(_:)))
        main.addItem(submenu: edit, title: "편집")

        let view = NSMenu(title: "보기")
        _ = add(view, "확대", #selector(EditorWindowController.zoomInCommand(_:)), "+")
        _ = add(view, "축소", #selector(EditorWindowController.zoomOutCommand(_:)), "-")
        let zoomMenu = NSMenu(title: "확대/축소")
        for z in ZoomLevel.allCases {
            _ = add(zoomMenu, z.label, #selector(EditorWindowController.zoomTo(_:)), z.menuKey, tag: z.rawValue)
        }
        zoomMenu.addItem(.separator())
        _ = add(zoomMenu, ZoomLevel.fitLabel, #selector(EditorWindowController.zoomToFit(_:)), ZoomLevel.fitMenuKey)
        view.addItem(submenu: zoomMenu, title: "확대/축소")
        view.addItem(.separator())
        _ = add(view, "전체 화면 시작", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        main.addItem(submenu: view, title: "보기")

        let image = NSMenu(title: "이미지")
        _ = add(image, "대칭", #selector(EditorWindowController.flipImage(_:)), "f", [.command, .shift])
        _ = add(image, "시계 방향으로 회전", #selector(EditorWindowController.rotateClockwise(_:)), "r")
        _ = add(image, "시계 반대 방향으로 회전", #selector(EditorWindowController.rotateCounterClockwise(_:)), "r", [.command, .shift])
        image.addItem(.separator())
        _ = add(image, "크기 조정…", #selector(EditorWindowController.resizeImageCommand(_:)))
        _ = add(image, "여백 추가", #selector(EditorWindowController.expandCanvasCommand(_:)))
        main.addItem(submenu: image, title: "이미지")

        let tools = NSMenu(title: "도구")
        for t in ToolKind.allCases where t != .select {
            _ = add(tools, t.label, #selector(EditorWindowController.selectToolFromMenu(_:)), t.menuKey, [.command, .option], tag: t.rawValue)
        }
        tools.addItem(.separator())
        let sizeMenu = NSMenu(title: "도구 크기")
        for (i, label) in Palette.sizeLabels.enumerated() {
            _ = add(sizeMenu, label, #selector(EditorWindowController.selectSizeFromMenu(_:)), "\(i + 1)", [.command, .option], tag: i)
        }
        tools.addItem(submenu: sizeMenu, title: "도구 크기")
        main.addItem(submenu: tools, title: "도구")

        let capture = NSMenu(title: "캡처")
        for cmd in CaptureCommand.allCases {
            _ = add(capture, cmd.label, #selector(captureCommand(_:)), cmd.keyEquivalent, cmd.modifiers, target: self, tag: cmd.rawValue)
        }
        capture.addItem(.separator())
        _ = add(capture, "이미지 또는 PDF 열기…", #selector(openDocument(_:)), target: self)
        main.addItem(submenu: capture, title: "캡처")

        shareMenu.delegate = self
        main.addItem(submenu: shareMenu, title: "공유")

        let window = NSMenu(title: "윈도우")
        _ = add(window, "최소화", #selector(NSWindow.performMiniaturize(_:)), "m")
        _ = add(window, "확대/축소", #selector(NSWindow.performZoom(_:)))
        window.addItem(.separator())
        _ = add(window, "모두 앞으로 가져오기", #selector(NSApplication.arrangeInFront(_:)))
        main.addItem(submenu: window, title: "윈도우")
        NSApp.windowsMenu = window

        let help = NSMenu(title: "도움말")
        _ = add(help, "\(AppInfo.displayName) 사용 안내", #selector(showHelp(_:)), "?", target: self)
        main.addItem(submenu: help, title: "도움말")
        NSApp.helpMenu = help

        return main
    }
}

extension NSMenu {
    func addItem(submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        submenu.title = title
        item.submenu = submenu
        addItem(item)
    }
}
