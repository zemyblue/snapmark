import AppKit
import ServiceManagement

/// 환경설정 "일반" 칸(Skitch 환경설정과 같은 항목, 계정·동기화 칸은 없음).
final class PreferencesWindowController: NSWindowController {
    static let shared = PreferencesWindowController()

    private var delayLabel: NSTextField!
    private var slider: NSSlider!
    private var radios: [PDFScaleMode: NSButton] = [:]
    private var loginBox: NSButton!

    /// 체크 상자 항목. 순서도 여기서만 정한다.
    private static let checkItems: [(DefaultsKey, String)] = [
        (.arrowAtShapeStart, "도형 시작점에 화살표 넣기"),
        (.typeToCreateText, "캔버스에 입력하면 새 텍스트 만들기"),
        (.autoExpandCanvas, "자동 확장 캔버스"),
        (.showCaptureOptions, "화면 캡처 후에 고급 옵션 표시"),
        (.autoCheckUpdates, "새 버전 자동으로 확인"),
    ]

    init() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 330),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "환경설정"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        var rows: [NSView] = []
        for (key, title) in Self.checkItems {
            let b = NSButton(checkboxWithTitle: title, target: self, action: #selector(checkChanged(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(key.rawValue)
            b.state = key.bool ? .on : .off
            rows.append(b)
        }

        slider = NSSlider(value: Double(CaptureMode.timerSeconds), minValue: Double(DefaultsKey.captureDelayRange.lowerBound),
                          maxValue: Double(DefaultsKey.captureDelayRange.upperBound), target: self, action: #selector(delayChanged(_:)))
        slider.numberOfTickMarks = DefaultsKey.captureDelayRange.count
        slider.allowsTickMarkValuesOnly = true
        slider.widthAnchor.constraint(equalToConstant: 220).isActive = true
        delayLabel = NSTextField(labelWithString: "")
        let delayRow = NSStackView(views: [NSTextField(labelWithString: "화면 캡처까지 대기 시간:"), slider, delayLabel])
        delayRow.spacing = 12
        rows.append(delayRow)

        var radioViews: [NSView] = []
        for mode in PDFScaleMode.allCases {
            let r = NSButton(radioButtonWithTitle: mode.label, target: self, action: #selector(pdfChanged(_:)))
            r.tag = mode.rawValue
            radios[mode] = r
            radioViews.append(r)
        }
        let radioStack = NSStackView(views: radioViews)
        radioStack.orientation = .vertical
        radioStack.alignment = .leading
        let pdfRow = NSStackView(views: [NSTextField(labelWithString: "PDF 100% 비율:"), radioStack])
        pdfRow.alignment = .top
        pdfRow.spacing = 12
        rows.append(pdfRow)

        loginBox = NSButton(checkboxWithTitle: "로그인할 때 \(AppInfo.displayName) 시작", target: self, action: #selector(loginChanged(_:)))
        rows.append(loginBox)

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 28, bottom: 24, right: 28)
        stack.setCustomSpacing(22, after: rows[Self.checkItems.count - 1])
        stack.setCustomSpacing(22, after: delayRow)
        stack.setCustomSpacing(22, after: pdfRow)
        window?.contentView = stack
        refresh()
    }

    override func showWindow(_ sender: Any?) {
        refresh()
        super.showWindow(sender)
    }

    private func refresh() {
        slider.integerValue = CaptureMode.timerSeconds
        delayLabel.stringValue = "\(CaptureMode.timerSeconds) 초"
        let mode = PDFScaleMode(rawValue: UserDefaults.standard.integer(forKey: DefaultsKey.pdfScaleMode.rawValue)) ?? .printSize
        for (m, r) in radios { r.state = m == mode ? .on : .off }
        loginBox.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func checkChanged(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let key = DefaultsKey(rawValue: raw) else { return }
        UserDefaults.standard.set(sender.state == .on, forKey: key.rawValue)
    }

    @objc private func delayChanged(_ sender: NSSlider) {
        UserDefaults.standard.set(sender.integerValue, forKey: DefaultsKey.captureDelay.rawValue)
        refresh()
    }

    @objc private func pdfChanged(_ sender: NSButton) {
        UserDefaults.standard.set(sender.tag, forKey: DefaultsKey.pdfScaleMode.rawValue)
        refresh()
    }

    @objc private func loginChanged(_ sender: NSButton) {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            let alert = NSAlert(error: error)
            alert.informativeText = "앱을 응용 프로그램 폴더에 둔 뒤 다시 시도하세요."
            alert.runModal()
        }
        refresh()
    }
}
