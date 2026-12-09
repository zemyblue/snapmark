import AppKit
import Carbon.HIToolbox

/// macOS 기본 screencapture 명령으로 화면을 찍는다.
enum Capture {
    private static var running = false

    static func run(_ mode: CaptureMode, completion: @escaping (URL?) -> Void) {
        run(arguments: mode.screencaptureArguments, completion: completion)
    }

    /// 마지막으로 찍은 영역(화면 좌표, 왼쪽 위 원점). 영역 캡처 창이 정한다.
    static var lastArea: CGRect? {
        get {
            guard let s = UserDefaults.standard.string(forKey: DefaultsKey.lastCaptureRect.rawValue) else { return nil }
            let r = NSRectFromString(s)
            return r.width > 0 && r.height > 0 ? r : nil
        }
        set { UserDefaults.standard.set(newValue.map { NSStringFromRect($0) }, forKey: DefaultsKey.lastCaptureRect.rawValue) }
    }

    /// screencapture -R 인자("x,y,w,h").
    static func rectArgument(_ r: CGRect) -> String {
        "\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))"
    }

    static func run(arguments: [String], completion: @escaping (URL?) -> Void) {
        guard !running else { return }
        if !CGPreflightScreenCaptureAccess() {
            // 처음이면 시스템이 화면 기록 권한을 묻는다. 허용해도 앱을 다시 켜야 적용된다.
            if !CGRequestScreenCaptureAccess() {
                showPermissionAlert()
                completion(nil)
                return
            }
        }
        running = true
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(AppInfo.name)-capture", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(UUID().uuidString).png")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = arguments + [url.path]
        process.terminationHandler = { _ in
            DispatchQueue.main.async {
                running = false
                completion(FileManager.default.fileExists(atPath: url.path) ? url : nil)
            }
        }
        do {
            try process.run()
        } catch {
            running = false
            completion(nil)
        }
    }

    static let screenRecordingSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    private static func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "화면 기록 권한이 필요합니다"
        alert.informativeText = "시스템 설정 > 개인정보 보호 및 보안 > 화면 및 시스템 오디오 기록에서 \(AppInfo.displayName)(Snapmark)를 켠 뒤, 앱을 종료하고 다시 실행하세요."
        alert.addButton(withTitle: "설정 열기")
        alert.addButton(withTitle: "닫기")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(screenRecordingSettingsURL)
        }
    }

    static func timestampTitle(prefix: String = "스크린샷") -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "\(prefix) \(f.string(from: Date()))"
    }
}

/// 전역 단축키. Carbon 단축키는 손쉬운 사용 권한이 필요 없다.
final class HotKeyCenter {
    static let shared = HotKeyCenter()
    private var refs: [EventHotKeyRef?] = []
    private var handlers: [UInt32: () -> Void] = [:]
    private var installed = false

    /// 등록에 성공하면 true. 다른 앱이 이미 쓰는 조합이면 false.
    @discardableResult
    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) -> Bool {
        installIfNeeded()
        handlers[id] = handler
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x534E_4D4B), id: id) // 'SNMK'
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr { refs.append(ref); return true }
        NSLog("단축키 등록 실패 id=\(id) status=\(status)")
        return false
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { HotKeyCenter.shared.handlers[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
