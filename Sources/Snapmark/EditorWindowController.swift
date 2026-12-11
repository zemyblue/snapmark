import AppKit
import UniformTypeIdentifiers

/// 편집 창의 뿌리 뷰. 위 막대·도구 열·캔버스·아래 막대를 직접 배치한다.
final class EditorRootView: NSView {
    var onLayout: (() -> Void)?
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// 이미지 하나를 편집하는 창(Skitch 편집 창과 같은 배치).
final class EditorWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, ToolColumnDelegate,
    NSSharingServicePickerDelegate {
    let canvas: CanvasView
    private(set) var documentName: String
    private(set) var format: ExportFormat = .saved
    private(set) var isDirty = false
    private var savedURL: URL?
    /// 휴지통으로 지울 때는 저장 확인 없이 닫는다.
    private var closingWithoutPrompt = false

    let root = EditorRootView()
    let topBar: TopBarView
    let column = ToolColumnView()
    let scrollView = NSScrollView()
    let bottomBar: BottomBarView
    let dragTab = DragTabWindow()
    let cropStrip = CropStripView()
    /// 자르기 모드를 마치면 돌아갈 도구.
    private var toolBeforeCrop: ToolKind = .arrow
    private var popover: NSPopover?

    var onClose: ((EditorWindowController) -> Void)?
    var onOpenImage: ((URL) -> Void)?

    /// 앱 안에서만 쓰는 주석 클립보드(잘라내기·복사한 주석).
    private static var annotationClipboard: (annotation: Annotation, changeCount: Int)?

    var title: String { documentName }

    init(image: CGImage, pixelScale: CGFloat, title: String) {
        documentName = title
        canvas = CanvasView(image: image, pixelScale: pixelScale)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: WindowLayout.defaultSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = AppInfo.displayName
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.topBar
        window.minSize = WindowLayout.minSize
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        topBar = TopBarView(target: NSObject())
        bottomBar = BottomBarView(target: NSObject())
        super.init(window: window)
        topBar.retarget(to: self)
        bottomBar.retarget(to: self)
        window.delegate = self
        buildUI()
        sizeWindow()
        canvas.onChange = { [weak self] in self?.documentChanged() }
        canvas.onColorChange = { [weak self] in
            guard let self else { return }
            self.column.setColor(self.canvas.color)
        }
        canvas.onToolShortcut = { [weak self] t in self?.select(tool: t) }
        canvas.onOpenImage = { [weak self] url in self?.onOpenImage?(url) }
        canvas.onZoomChange = { [weak self] in self?.updateBottomBar() }
        canvas.onEscape = { [weak self] in self?.column.closeSub(animated: true) }
        // Skitch: 하위 열이 열린 채 캔버스를 누르면 하위 열만 닫고 그 누름으로는 아무것도 하지 않는다.
        canvas.onMouseDownIntercept = { [weak self] in self?.column.closeSubForOutsideClick() ?? false }
        canvas.onToolChange = { [weak self] in self?.toolDidChange() }
        canvas.onCropChange = { [weak self] in self?.updateCropStrip() }
        canvas.onCropCommand = { [weak self] apply in apply ? self?.finishCrop(apply: true) : self?.finishCrop(apply: false) }
        cropStrip.onApply = { [weak self] in self?.finishCrop(apply: true) }
        cropStrip.onCancel = { [weak self] in self?.finishCrop(apply: false) }
        cropStrip.onModeChange = { [weak self] m in
            self?.canvas.cropMode = m
            self?.window?.makeFirstResponder(self?.canvas)
        }
        cropStrip.onSizeTyped = { [weak self] field, v in self?.cropSizeTyped(field, v) }
        select(tool: .arrow)
        updateBottomBar()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: 화면 구성

    private func buildUI() {
        guard let window else { return }
        window.contentView = root
        column.delegate = self
        scrollView.documentView = canvas
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.canvas
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged(_:)),
                                               name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        cropStrip.isHidden = true
        for v in [scrollView, cropStrip, column, topBar, bottomBar] as [NSView] { root.addSubview(v) }
        root.onLayout = { [weak self] in self?.layoutChrome() }
        bottomBar.onRename = { [weak self] name in self?.rename(name) }
        dragTab.tabView.fileProvider = { [weak self] in self?.exportForDrag() }
        dragTab.tabView.onDragged = { [weak self] in self?.markClean() }
    }

    private func layoutChrome() {
        let b = root.bounds
        let top = WindowLayout.topChrome, bottom = WindowLayout.bottomBarHeight
        topBar.frame = CGRect(x: 0, y: 0, width: b.width, height: top)
        column.frame = CGRect(x: 0, y: top, width: ColumnLayout.width, height: max(0, b.height - top - bottom))
        column.windowHeight = b.height
        scrollView.frame = CGRect(x: ColumnLayout.width, y: top, width: max(0, b.width - ColumnLayout.width - WindowLayout.canvasRightInset),
                                  height: max(0, b.height - top - bottom))
        bottomBar.frame = CGRect(x: 0, y: b.height - bottom, width: b.width, height: bottom)
        cropStrip.frame = CGRect(x: scrollView.frame.minX, y: top, width: scrollView.frame.width, height: CropStripLayout.height)
        canvas.relayout()
        placeDragTab()
    }

    @objc private func viewportChanged(_ note: Notification) {
        canvas.relayout()
        updateBottomBar()
    }

    private func sizeWindow() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = NSSize(width: min(WindowLayout.defaultSize.width, visible.width),
                          height: min(WindowLayout.defaultSize.height, visible.height - BottomBarLayout.dragTabSize.height))
        window.setContentSize(size)
        window.center()
    }

    private func placeDragTab() {
        guard let window, window.isVisible, canvas.tool != .crop else { return }
        if dragTab.parent == nil, !window.styleMask.contains(.fullScreen) {
            window.addChildWindow(dragTab, ordered: .above)
        }
        dragTab.place(relativeTo: window)
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        placeDragTab()
    }

    func windowDidResize(_ notification: Notification) { placeDragTab() }
    func windowDidMove(_ notification: Notification) { placeDragTab() }
    func windowDidMiniaturize(_ notification: Notification) { dragTab.orderOut(nil) }
    func windowDidDeminiaturize(_ notification: Notification) { placeDragTab(); dragTab.orderFront(nil) }
    func windowWillEnterFullScreen(_ notification: Notification) {
        window?.removeChildWindow(dragTab)
        dragTab.orderOut(nil)
    }
    func windowDidExitFullScreen(_ notification: Notification) { placeDragTab(); dragTab.orderFront(nil) }

    // MARK: 상태 표시

    private func updateBottomBar() {
        bottomBar.zoomButton.text = canvas.zoomLabel
        bottomBar.nameButton.text = documentName
        bottomBar.formatButton.text = ".\(format.fileExtension)"
        let px = canvas.imagePixelSize
        bottomBar.sizeLabel.stringValue = "\(Int(px.width)) x \(Int(px.height))"
        bottomBar.needsLayout = true
        dragTab.tabView.format = format
    }

    private func rename(_ name: String) {
        documentName = name
        savedURL = nil
        updateBottomBar()
    }

    // MARK: 도구

    // MARK: 자르기 모드

    private func toolDidChange() {
        let cropping = canvas.tool == .crop
        if !cropping { toolBeforeCrop = canvas.tool }
        if cropStrip.isHidden == !cropping { return }
        cropStrip.isHidden = !cropping
        if cropping {
            cropStrip.setMode(canvas.cropMode)
            updateCropStrip()
            // Skitch 처럼 자르기 중에는 끌어내기 탭을 숨긴다.
            dragTab.orderOut(nil)
        } else {
            cropStrip.endEditing()
            placeDragTab()
            dragTab.orderFront(nil)
        }
        updateBottomBar()
    }

    private func updateCropStrip() {
        guard canvas.tool == .crop else { return }
        switch canvas.cropMode {
        case .crop: cropStrip.setSize((canvas.cropRect ?? canvas.fullImageRect).size)
        case .resize: cropStrip.setSize(canvas.previewPixelSize)
        }
        updateBottomBar()
    }

    private func cropSizeTyped(_ field: CropStripView.Field, _ v: Int) {
        let size = canvas.imagePixelSize
        switch canvas.cropMode {
        case .crop:
            if field == .width { canvas.setCropSize(width: CGFloat(v)) } else { canvas.setCropSize(height: CGFloat(v)) }
        case .resize:
            // 비율을 지키며 크기를 바꾼다. 다른 칸은 따라 바뀐다.
            let k = CGFloat(v) / (field == .width ? size.width : size.height)
            canvas.resizePreview = min(max(k, 1 / max(size.width, size.height)), CropStripLayout.maxResizeScale)
            // 다른 칸은 onCropChange → updateCropStrip 에서 따라 바뀐다(입력 중인 칸은 그대로).
        }
    }

    /// 적용(Enter·적용 버튼) 또는 취소(Esc·취소 버튼). 끝나면 자르기 전 도구로 돌아간다.
    func finishCrop(apply: Bool) {
        guard canvas.tool == .crop else { return }
        cropStrip.endEditing()
        if apply {
            switch canvas.cropMode {
            case .crop:
                if !canvas.cropIsWholeImage { canvas.applyCrop() }
            case .resize:
                let k = canvas.resizePreview
                canvas.resizePreview = 1
                if abs(k - 1) > 0.0001 { canvas.resizeImage(scale: k) }
            }
        } else {
            canvas.cancelCrop()
        }
        select(tool: toolBeforeCrop)
        window?.makeFirstResponder(canvas)
    }

    func select(tool t: ToolKind) {
        canvas.tool = t
        column.setTool(t)
        if t == .stamp { column.setStamp(canvas.stampKind) }
    }

    func toolColumn(_ column: ToolColumnView, didSelect tool: ToolKind) {
        canvas.tool = tool
        window?.makeFirstResponder(canvas)
    }

    func toolColumn(_ column: ToolColumnView, didSelectStamp kind: StampKind) { canvas.applyStamp(kind) }

    func toolColumn(_ column: ToolColumnView, didSelectColor color: NSColor) {
        canvas.applyColor(color)
        window?.makeFirstResponder(canvas)
    }

    func toolColumnDidRequestCustomColor(_ column: ToolColumnView) {
        let panel = NSColorPanel.shared
        panel.setTarget(self)
        panel.setAction(#selector(customColorChanged(_:)))
        panel.color = canvas.color
        panel.orderFront(nil)
    }

    @objc private func customColorChanged(_ sender: NSColorPanel) {
        canvas.applyColor(sender.color)
        column.setColor(sender.color)
    }

    func toolColumn(_ column: ToolColumnView, didSelectSize index: Int) {
        canvas.applySize(index)
        window?.makeFirstResponder(canvas)
    }

    @objc func selectToolFromMenu(_ sender: NSMenuItem) {
        if let t = ToolKind(rawValue: sender.tag) { select(tool: t) }
    }

    @objc func selectSizeFromMenu(_ sender: NSMenuItem) {
        canvas.applySize(sender.tag)
        column.setSize(sender.tag)
    }

    private func documentChanged() {
        isDirty = canvas.hasAnnotations || canvas.canUndo
        if isDirty { hasUnkeptContent = true }
        window?.isDocumentEdited = isDirty
        column.setColor(canvas.color)
        updateBottomBar()
    }

    private func markClean() {
        isDirty = false
        hasUnkeptContent = false
        window?.isDocumentEdited = false
    }

    /// 다른 이미지로 바꾸면 잃게 되는 내용이 있는지(저장·복사·끌어내기를 하지 않은 캡처나 주석).
    /// 빈 캔버스로 시작했거나 저장한 뒤 바뀐 것이 없으면 false.
    var hasUnkeptContent = true

    /// 새 이미지로 바꿀 때 지금 노트를 어떻게 할지.
    enum ReplaceChoice { case save, discard, cancel }

    /// 시험에서 확인 창 대신 답을 정한다.
    static var replaceChoiceOverride: (() -> ReplaceChoice)?
    /// 시험에서 확인 창이 몇 번 떴는지 센다.
    private(set) static var replacePromptCount = 0

    private func askReplaceChoice() -> ReplaceChoice {
        switch Self.makeReplaceAlert().runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }

    static func makeReplaceAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "현재 노트를 새 이미지로 바꿀까요?"
        alert.informativeText = "지금 노트는 저장하거나 복사하지 않았습니다. 지우고 바꾸면 되돌릴 수 없습니다."
        alert.addButton(withTitle: "저장하고 바꾸기…")
        alert.addButton(withTitle: "지우고 바꾸기")
        alert.addButton(withTitle: "취소")
        return alert
    }

    /// 이 창에 새 이미지를 연다(창을 새로 만들지 않는다).
    /// 잃게 되는 내용이 있으면 저장할지, 지우고 바꿀지, 그만둘지 먼저 묻는다. 바꿨으면 true.
    @discardableResult
    func replace(image: CGImage, pixelScale: CGFloat, title: String, hasContent: Bool) -> Bool {
        canvas.finishTextEditing()
        if hasUnkeptContent || isDirty {
            Self.replacePromptCount += 1
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            switch Self.replaceChoiceOverride?() ?? askReplaceChoice() {
            case .save: guard runSavePanel() else { return false }
            case .discard: break
            case .cancel: return false
            }
        }
        if canvas.tool == .crop { finishCrop(apply: false) }
        column.closeSub(animated: false)
        canvas.load(image: image, pixelScale: pixelScale)
        documentName = title
        savedURL = nil
        markClean()
        hasUnkeptContent = hasContent
        updateBottomBar()
        return true
    }

    // MARK: 위 막대

    @objc func captureFromBar(_ sender: Any?) { appDelegate?.capture(.area) }

    @objc func showCapturePopover(_ sender: NSView) {
        if let p = popover, p.isShown { p.close(); return }
        let vc = CapturePopoverController()
        vc.onSelect = { [weak self] item in
            self?.popover?.close()
            self?.performPopoverItem(item)
        }
        let p = NSPopover()
        p.contentViewController = vc
        p.behavior = .transient
        p.appearance = NSAppearance(named: .darkAqua)
        p.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        popover = p
    }

    private func performPopoverItem(_ item: CapturePopoverItem) {
        guard let app = appDelegate else { return }
        switch item {
        case .fullScreen: app.capture(.fullScreen)
        case .area: app.capture(.area)
        case .timed: app.capture(.timedFullScreen)
        case .open: app.openDocument(nil)
        case .blank: app.newBlankCanvas(nil)
        }
    }

    private var appDelegate: AppDelegate? { NSApp.delegate as? AppDelegate }

    @objc func showSharePicker(_ sender: NSView) {
        guard let url = exportForDrag() else { NSSound.beep(); return }
        let picker = NSSharingServicePicker(items: [url])
        picker.delegate = self
        picker.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    @objc func trashNote(_ sender: Any?) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "현재 노트 삭제"
        alert.informativeText = "현재 노트를 삭제하려고 합니다.\n이 작업을 실행 취소할 수 없습니다."
        alert.addButton(withTitle: "노트 삭제")
        alert.addButton(withTitle: "취소")
        alert.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self else { return }
            self.closingWithoutPrompt = true
            self.window?.close()
        }
    }

    // MARK: 아래 막대

    @objc func showZoomMenu(_ sender: NSView) {
        let menu = NSMenu()
        for z in ZoomLevel.allCases {
            let item = menu.addItem(withTitle: z.label, action: #selector(zoomTo(_:)), keyEquivalent: "")
            item.tag = z.rawValue
            item.target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: ZoomLevel.fitLabel, action: #selector(zoomToFit(_:)), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc func showFormatMenu(_ sender: NSView) {
        let menu = NSMenu()
        for f in ExportFormat.allCases {
            let item = menu.addItem(withTitle: f.label, action: #selector(formatChosen(_:)), keyEquivalent: "")
            item.tag = f.rawValue
            item.target = self
            item.state = f == format ? .on : .off
        }
        menu.popUp(positioning: menu.item(withTag: format.rawValue), at: CGPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc func formatChosen(_ sender: NSMenuItem) {
        guard let f = ExportFormat(rawValue: sender.tag) else { return }
        format = f
        ExportFormat.saved = f
        savedURL = nil
        updateBottomBar()
    }

    // MARK: 보기

    @objc func zoomTo(_ sender: NSMenuItem) {
        guard let z = ZoomLevel(rawValue: sender.tag) else { return }
        canvas.zoom = z.scale
    }

    @objc func zoomToFit(_ sender: Any?) { canvas.zoom = nil }
    @objc func zoomInCommand(_ sender: Any?) { canvas.zoomIn() }
    @objc func zoomOutCommand(_ sender: Any?) { canvas.zoomOut() }

    // MARK: 편집 명령 (응답자 사슬로 들어온다)

    @objc func undoEdit(_ sender: Any?) { canvas.undo() }
    @objc func redoEdit(_ sender: Any?) { canvas.redo() }

    /// 복사: 고른 주석이 있으면 주석(앱 안), 이미지도 함께 클립보드에 넣는다.
    @objc func copy(_ sender: Any?) {
        writeImageToPasteboard()
        if let a = canvas.selectedAnnotation {
            Self.annotationClipboard = (a, NSPasteboard.general.changeCount)
        }
        markClean()
    }

    @objc func copyImage(_ sender: Any?) {
        writeImageToPasteboard()
        markClean()
    }

    @objc func cut(_ sender: Any?) {
        guard let a = canvas.selectedAnnotation else { NSSound.beep(); return }
        writeImageToPasteboard()
        Self.annotationClipboard = (a, NSPasteboard.general.changeCount)
        canvas.deleteSelected()
    }

    @objc func paste(_ sender: Any?) {
        if let clip = Self.annotationClipboard, clip.changeCount == NSPasteboard.general.changeCount {
            canvas.paste(annotation: clip.annotation)
        } else {
            appDelegate?.newFromClipboard(sender)
        }
    }

    private func writeImageToPasteboard() {
        guard let img = canvas.flattened(), let png = Renderer.data(img, format: .png, pixelScale: canvas.pixelScale) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        let rep = NSBitmapImageRep(cgImage: img)
        rep.size = NSSize(width: CGFloat(img.width) / canvas.pixelScale, height: CGFloat(img.height) / canvas.pixelScale)
        if let tiff = rep.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        pb.writeObjects([item])
    }

    @objc func delete(_ sender: Any?) { canvas.deleteSelected() }
    @objc func clearAllAnnotations(_ sender: Any?) { canvas.clearAnnotations() }

    // MARK: 이미지

    @objc func flipImage(_ sender: Any?) { canvas.flipHorizontal() }
    @objc func rotateClockwise(_ sender: Any?) { canvas.rotate(clockwise: true) }
    @objc func rotateCounterClockwise(_ sender: Any?) { canvas.rotate(clockwise: false) }
    @objc func expandCanvasCommand(_ sender: Any?) { canvas.expandCanvas(points: Int(CanvasLayout.expandStep)) }

    @objc func resizeImageCommand(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "이미지 크기 조정"
        alert.informativeText = "현재 \(Int(canvas.imagePixelSize.width)) × \(Int(canvas.imagePixelSize.height)) 픽셀. 비율(%)을 입력하세요."
        let field = NSTextField(string: "50")
        field.frame = NSRect(x: 0, y: 0, width: 120, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "적용")
        alert.addButton(withTitle: "취소")
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let pct = Double(field.stringValue), pct > 0, pct <= 400 else { return }
            self?.canvas.resizeImage(scale: CGFloat(pct / 100))
        }
    }

    @objc func applyCrop(_ sender: Any?) { finishCrop(apply: true) }
    @objc func cancelCrop(_ sender: Any?) { finishCrop(apply: false) }

    // MARK: 공유

    /// 공유 메뉴용 임시 파일.
    func shareFileURL() -> URL? { exportForDrag() }

    @objc func setDesktopPicture(_ sender: Any?) {
        guard let img = canvas.flattened(), let data = Renderer.data(img, format: .png, pixelScale: canvas.pixelScale),
              let screen = window?.screen ?? NSScreen.main else { return }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppInfo.name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("desktop-\(UUID().uuidString).png")
        do {
            try data.write(to: url)
            try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undoEdit(_:)): return canvas.canUndo || canvas.isEditingText
        case #selector(redoEdit(_:)): return canvas.canRedo
        case #selector(delete(_:)), #selector(cut(_:)): return canvas.selectedAnnotation != nil
        case #selector(clearAllAnnotations(_:)): return canvas.hasAnnotations
        case #selector(applyCrop(_:)), #selector(cancelCrop(_:)): return canvas.tool == .crop
        case #selector(selectToolFromMenu(_:)):
            item.state = canvas.tool.rawValue == item.tag ? .on : .off
            return true
        case #selector(selectSizeFromMenu(_:)):
            item.state = canvas.sizeIndex == item.tag ? .on : .off
            return true
        case #selector(zoomTo(_:)):
            item.state = ZoomLevel(rawValue: item.tag).map { canvas.zoom == $0.scale } == true ? .on : .off
            return true
        case #selector(zoomToFit(_:)):
            item.state = canvas.zoom == nil ? .on : .off
            return true
        default: return true
        }
    }

    // MARK: 저장·내보내기·인쇄

    /// 저장 ⌘S: 한 번 저장한 곳이 있으면 그대로 덮어쓴다.
    @objc func saveDocument(_ sender: Any?) {
        if let url = savedURL { _ = write(to: url, format: format) } else { _ = runSavePanel() }
    }

    /// 내보내기 ⌘E: 항상 저장 창을 연다.
    @objc func exportDocument(_ sender: Any?) { _ = runSavePanel() }

    /// 저장했으면 true.
    @discardableResult
    func runSavePanel() -> Bool {
        let panel = NSSavePanel()
        var chosen = format
        panel.nameFieldStringValue = "\(safeFileName).\(chosen.fileExtension)"
        panel.allowedContentTypes = [chosen.contentType]
        panel.isExtensionHidden = false

        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for f in ExportFormat.allCases { popup.addItem(withTitle: f.label); popup.lastItem?.tag = f.rawValue }
        popup.selectItem(withTag: chosen.rawValue)
        let handler = PopupHandler { tag in
            guard let f = ExportFormat(rawValue: tag) else { return }
            chosen = f
            panel.allowedContentTypes = [f.contentType]
            let name = panel.nameFieldStringValue as NSString
            let knownExtensions = Set(ExportFormat.allCases.map(\.fileExtension))
            let base = knownExtensions.contains(name.pathExtension.lowercased()) ? name.deletingPathExtension : name as String
            panel.nameFieldStringValue = "\(base).\(f.fileExtension)"
        }
        popup.target = handler
        popup.action = #selector(PopupHandler.changed(_:))
        let label = NSTextField(labelWithString: "형식:")
        let accessory = NSStackView(views: [label, popup])
        accessory.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        panel.accessoryView = accessory

        let resp = withExtendedLifetime(handler) { panel.runModal() }
        guard resp == .OK, let url = panel.url else { return false }
        guard write(to: url, format: chosen) else { return false }
        format = chosen
        ExportFormat.saved = chosen
        savedURL = url
        documentName = url.deletingPathExtension().lastPathComponent
        updateBottomBar()
        return true
    }

    private func write(to url: URL, format f: ExportFormat) -> Bool {
        guard let img = canvas.flattened(), let data = Renderer.data(img, format: f, pixelScale: canvas.pixelScale) else { return false }
        do {
            try data.write(to: url)
            markClean()
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    @objc func printDocument(_ sender: Any?) {
        guard let img = canvas.flattened() else { return }
        let size = NSSize(width: CGFloat(img.width) / canvas.pixelScale, height: CGFloat(img.height) / canvas.pixelScale)
        let view = NSImageView(frame: CGRect(origin: .zero, size: size))
        view.image = NSImage(cgImage: img, size: size)
        view.imageScaling = .scaleProportionallyUpOrDown
        let info = NSPrintInfo.shared
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        let op = NSPrintOperation(view: view, printInfo: info)
        if let window { op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil) } else { op.run() }
    }

    private var safeFileName: String {
        documentName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
    }

    /// 끌어내기·공유용 임시 파일(현재 형식).
    private func exportForDrag() -> URL? {
        guard let img = canvas.flattened(),
              let data = Renderer.data(img, format: format, pixelScale: canvas.pixelScale) else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(AppInfo.name)-drag", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(safeFileName).\(format.fileExtension)")
        do { try data.write(to: url); return url } catch { return nil }
    }

    // MARK: 창 닫기

    /// 닫거나 종료할 때 저장할지 물어야 하는지: 주석·변경이 있거나, 저장·복사·끌어내기를 하지 않은 캡처가 있으면 true.
    var needsSavePrompt: Bool { isDirty || hasUnkeptContent }

    /// 시험에서 닫기 확인 창 대신 답을 정한다.
    static var closeChoiceOverride: (() -> ReplaceChoice)?
    /// 시험에서 닫기 확인 창이 몇 번 떴는지 센다.
    private(set) static var closePromptCount = 0

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.finishTextEditing() // 입력 중인 글도 저장 여부 판단에 넣는다
        guard needsSavePrompt, !closingWithoutPrompt else { return true }
        Self.closePromptCount += 1
        switch Self.closeChoiceOverride?() ?? askCloseChoice() {
        case .save: return runSavePanel()
        case .discard: return true
        case .cancel: return false
        }
    }

    private func askCloseChoice() -> ReplaceChoice {
        switch Self.makeCloseAlert().runModal() {
        case .alertFirstButtonReturn: return .discard
        case .alertThirdButtonReturn: return .save
        default: return .cancel
        }
    }

    static func makeCloseAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "현재 노트 삭제"
        alert.informativeText = "저장하거나 복사하지 않은 변경이 있습니다. 현재 노트를 삭제하면 실행 취소할 수 없습니다."
        alert.addButton(withTitle: "노트 삭제")
        alert.addButton(withTitle: "취소")
        alert.addButton(withTitle: "저장…")
        return alert
    }

    func windowWillClose(_ notification: Notification) {
        popover?.close()
        window?.removeChildWindow(dragTab)
        dragTab.orderOut(nil)
        NotificationCenter.default.removeObserver(self)
        onClose?(self)
    }
}

/// 저장 창의 형식 선택을 받는 작은 대상 객체.
final class PopupHandler: NSObject {
    let handler: (Int) -> Void
    init(_ handler: @escaping (Int) -> Void) { self.handler = handler }
    @objc func changed(_ sender: NSPopUpButton) { handler(sender.selectedTag()) }
}

extension TopBarView {
    func retarget(to target: AnyObject) {
        for b in [saveButton, captureButton, captureMenuButton, shareButton, trashButton] { b.target = target }
    }
}

extension BottomBarView {
    func retarget(to target: AnyObject) {
        zoomButton.target = target
        formatButton.target = target
    }
}

extension NSColor {
    func isApproximately(_ other: NSColor) -> Bool {
        guard let a = usingColorSpace(.sRGB), let b = other.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) < 0.01 && abs(a.greenComponent - b.greenComponent) < 0.01
            && abs(a.blueComponent - b.blueComponent) < 0.01
    }
}
