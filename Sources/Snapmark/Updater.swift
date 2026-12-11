import AppKit
import CryptoKit

// MARK: - 버전

/// "v0.2.1", "0.2.1" 같은 버전 문자열을 숫자 묶음으로 바꿔 비교한다("0.10.0" > "0.9.0").
struct AppVersion: Comparable, CustomStringConvertible {
    let parts: [Int]

    init?(_ text: String) {
        var s = text.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        let nums = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !nums.isEmpty, nums.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        parts = nums.compactMap { $0 }
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }

    /// 앱 묶음의 Info.plist 에 적힌 버전.
    static func of(bundleAt url: URL) -> AppVersion? {
        guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let s = info["CFBundleShortVersionString"] as? String else { return nil }
        return AppVersion(s)
    }

    /// 지금 실행 중인 앱의 버전. 시험에서는 SNAPMARK_UPDATE_CURRENT 로 정한다.
    static var current: AppVersion? {
        if let s = ProcessInfo.processInfo.environment[UpdateConfig.currentVersionEnv] { return AppVersion(s) }
        return (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
    }
}

// MARK: - 설정

enum UpdateConfig {
    static let repository = "zemyblue/snapmark"
    /// 시험에서 릴리즈 정보(JSON) 주소를 바꾼다. file:// 도 된다.
    static let feedEnv = "SNAPMARK_UPDATE_FEED"
    static let currentVersionEnv = "SNAPMARK_UPDATE_CURRENT"
    static let checkInterval: TimeInterval = 24 * 60 * 60
    /// 자동 확인 시각이 됐는지 다시 보는 간격(앱이 메뉴 막대에 오래 떠 있으므로).
    static let pollInterval: TimeInterval = 60 * 60
    static let launchDelay: TimeInterval = 5
    static let digestPrefix = "sha256:"

    static var feedURL: URL {
        if let s = ProcessInfo.processInfo.environment[feedEnv], let u = URL(string: s) { return u }
        return URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    }

    /// build-app.sh 가 만드는 압축 파일 이름과 같아야 한다.
    static func assetName(for version: AppVersion) -> String { "\(AppInfo.name)-\(version).zip" }
    static let appBundleName = "\(AppInfo.name).app"
}

// MARK: - 릴리즈 정보

struct ReleaseInfo {
    let version: AppVersion
    let zipURL: URL
    /// GitHub 이 알려 주는 압축 파일의 SHA-256(소문자 16진수). 없으면 nil.
    let sha256: String?
    let pageURL: URL?
}

enum UpdateError: LocalizedError {
    case badResponse(String)
    case noAsset(String)
    case digestMismatch
    case badBundle(String)
    case notWritable(String)

    var errorDescription: String? {
        switch self {
        case .badResponse(let s): return "릴리즈 정보를 읽지 못했습니다: \(s)"
        case .noAsset(let name): return "릴리즈에 \(name) 파일이 없습니다."
        case .digestMismatch: return "받은 파일의 SHA-256 이 릴리즈에 적힌 값과 다릅니다."
        case .badBundle(let s): return "받은 앱을 확인하지 못했습니다: \(s)"
        case .notWritable(let path): return "\(path) 에 쓸 수 없어 자동으로 바꾸지 못합니다."
        }
    }
}

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: URL
        let digest: String?
    }
    let tag_name: String
    let draft: Bool?
    let prerelease: Bool?
    let html_url: URL?
    let assets: [Asset]
}

// MARK: - 받기, 확인, 바꾸기 (화면 없이도 쓴다)

enum UpdateEngine {
    /// 최신 릴리즈. 초안·미리 보기 릴리즈면 nil.
    static func parse(_ data: Data) throws -> ReleaseInfo? {
        let r: GitHubRelease
        do { r = try JSONDecoder().decode(GitHubRelease.self, from: data) } catch {
            throw UpdateError.badResponse(error.localizedDescription)
        }
        if r.draft == true || r.prerelease == true { return nil }
        guard let v = AppVersion(r.tag_name) else { throw UpdateError.badResponse("버전 \(r.tag_name)") }
        let name = UpdateConfig.assetName(for: v)
        guard let asset = r.assets.first(where: { $0.name == name }) else { throw UpdateError.noAsset(name) }
        var digest: String?
        if let d = asset.digest?.lowercased(), d.hasPrefix(UpdateConfig.digestPrefix) {
            digest = String(d.dropFirst(UpdateConfig.digestPrefix.count))
        }
        return ReleaseInfo(version: v, zipURL: asset.browser_download_url, sha256: digest, pageURL: r.html_url)
    }

    /// 주소에서 내용을 받는다(백그라운드에서 부른다).
    static func fetch(_ url: URL) throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(AppInfo.name, forHTTPHeaderField: "User-Agent")
        var result: Result<Data, Error> = .failure(UpdateError.badResponse("응답 없음"))
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { result = .failure(error) }
            else if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                result = .failure(UpdateError.badResponse("HTTP \(http.statusCode)"))
            } else if let data { result = .success(data) }
            done.signal()
        }.resume()
        done.wait()
        return try result.get()
    }

    static func latestRelease() throws -> ReleaseInfo? {
        try parse(fetch(UpdateConfig.feedURL))
    }

    /// 압축 파일을 받아 확인하고 풀어서, 바꿔 넣을 앱 묶음 위치를 돌려준다.
    static func download(_ info: ReleaseInfo) throws -> URL {
        let data = try fetch(info.zipURL)
        if let expected = info.sha256 {
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard actual == expected else { throw UpdateError.digestMismatch }
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("snapmark-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let zip = work.appendingPathComponent(UpdateConfig.assetName(for: info.version))
        try data.write(to: zip)
        let out = work.appendingPathComponent("unzipped")
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path])
        let app = out.appendingPathComponent(UpdateConfig.appBundleName)
        try verify(app: app, expected: info.version)
        return app
    }

    /// 받은 앱이 같은 앱(번들 ID)이고, 기대한 버전이며, 서명이 깨지지 않았는지 본다.
    static func verify(app: URL, expected: AppVersion) throws {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else {
            throw UpdateError.badBundle("Info.plist 없음")
        }
        guard info["CFBundleIdentifier"] as? String == AppInfo.bundleIdentifier else { throw UpdateError.badBundle("번들 ID 다름") }
        guard let v = AppVersion.of(bundleAt: app), v == expected else { throw UpdateError.badBundle("버전 다름") }
        do { try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) } catch {
            throw UpdateError.badBundle("서명 확인 실패")
        }
    }

    /// 지금 앱을 바꿔 넣을 수 있는지(앱 묶음이고, 들어 있는 폴더에 쓸 수 있는지).
    static func canReplace(_ target: URL) -> Bool {
        target.pathExtension == "app" && FileManager.default.isWritableFile(atPath: target.deletingLastPathComponent().path)
    }

    /// pid 프로세스가 끝나면 target 을 staged 로 바꾸고(실패하면 되돌린다), relaunch 면 새 앱을 연다.
    /// 앱과 따로 도는 셸로 실행하므로 앱이 종료한 뒤에도 이어서 돈다.
    @discardableResult
    static func launchSwap(pid: Int32, staged: URL, target: URL, relaunch: Bool) throws -> Process {
        let script = """
        pid="$1"; new="$2"; target="$3"; relaunch="$4"; work="$5"
        for _ in $(seq 1 600); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
        backup="$target.update-backup"
        rm -rf "$backup"
        if mv "$target" "$backup" && ditto "$new" "$target"; then
          rm -rf "$backup"
        else
          rm -rf "$target"; mv "$backup" "$target"
        fi
        xattr -dr com.apple.quarantine "$target" 2>/dev/null
        rm -rf "$work"
        [ "$relaunch" = "1" ] && open "$target"
        exit 0
        """
        let work = staged.deletingLastPathComponent().deletingLastPathComponent()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "snapmark-update", String(pid), staged.path, target.path, relaunch ? "1" : "0", work.path]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }

    /// 받은 뒤 쓰지 않게 된 임시 폴더를 지운다.
    static func discard(staged: URL) {
        try? FileManager.default.removeItem(at: staged.deletingLastPathComponent().deletingLastPathComponent())
    }

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError.badBundle("\((tool as NSString).lastPathComponent) 실패") }
    }
}

// MARK: - 앱 안의 업데이트 (확인 창, 자동 확인)

final class Updater {
    static let shared = Updater()

    /// 새 버전을 알렸을 때 사용자의 답.
    enum Choice { case install, later, skip }

    /// 시험에서 확인 창 대신 답을 정한다.
    static var choiceOverride: ((ReleaseInfo) -> Choice)?
    /// 시험에서 알림을 띄운 횟수.
    private(set) static var promptCount = 0

    private var timer: Timer?
    private var isChecking = false

    /// 앱이 뜬 뒤 자동 확인을 시작한다.
    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + UpdateConfig.launchDelay) { [weak self] in self?.checkIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: UpdateConfig.pollInterval, repeats: true) { [weak self] _ in
            self?.checkIfDue()
        }
    }

    /// 자동 확인이 켜져 있고 마지막 확인 뒤 하루가 지났으면 확인한다.
    func checkIfDue(now: Date = Date()) {
        guard DefaultsKey.autoCheckUpdates.bool else { return }
        let last = UserDefaults.standard.double(forKey: DefaultsKey.lastUpdateCheck.rawValue)
        guard now.timeIntervalSince1970 - last >= UpdateConfig.checkInterval else { return }
        check(userInitiated: false)
    }

    /// 메뉴 "업데이트 확인…".
    func check(userInitiated: Bool) {
        guard !isChecking else { return }
        isChecking = true
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try UpdateEngine.latestRelease() }
            DispatchQueue.main.async { [self] in
                isChecking = false
                if case .success = result {
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: DefaultsKey.lastUpdateCheck.rawValue)
                }
                handle(result, userInitiated: userInitiated)
            }
        }
    }

    func handle(_ result: Result<ReleaseInfo?, Error>, userInitiated: Bool) {
        let current = AppVersion.current
        switch result {
        case .failure(let error):
            if userInitiated { inform("업데이트를 확인하지 못했습니다", error.localizedDescription) }
        case .success(let info):
            guard let info, let current, current < info.version else {
                if userInitiated { inform("최신 버전입니다", "\(AppInfo.displayName) \(current?.description ?? "?") 이 가장 새 버전입니다.") }
                return
            }
            let skipped = UserDefaults.standard.string(forKey: DefaultsKey.skippedUpdateVersion.rawValue).flatMap(AppVersion.init)
            if !userInitiated, let skipped, skipped == info.version { return }
            Self.promptCount += 1
            switch Self.choiceOverride?(info) ?? ask(info, current: current) {
            case .install: install(info)
            case .later: break
            case .skip: UserDefaults.standard.set(info.version.description, forKey: DefaultsKey.skippedUpdateVersion.rawValue)
            }
        }
    }

    private func ask(_ info: ReleaseInfo, current: AppVersion) -> Choice {
        NSApp.activate(ignoringOtherApps: true)
        let alert = Self.makeAlert(info, current: current)
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .install
        case .alertThirdButtonReturn: return .skip
        default: return .later
        }
    }

    static func makeAlert(_ info: ReleaseInfo, current: AppVersion) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "\(AppInfo.displayName) \(info.version) 이 나왔습니다"
        alert.informativeText = "지금 버전은 \(current) 입니다. 업데이트하면 새 버전을 받아 바꿔 넣고 앱을 다시 시작합니다."
        alert.addButton(withTitle: "지금 업데이트")
        alert.addButton(withTitle: "나중에")
        alert.addButton(withTitle: "이 버전 건너뛰기")
        return alert
    }

    /// 받아서 확인한 뒤, 앱을 종료하면서 바꿔 넣고 다시 연다.
    /// 종료 중 저장 확인에서 취소하면 업데이트도 그만둔다.
    private func install(_ info: ReleaseInfo) {
        let target = Bundle.main.bundleURL
        guard UpdateEngine.canReplace(target) else {
            inform("자동으로 바꿀 수 없습니다", UpdateError.notWritable(target.deletingLastPathComponent().path).localizedDescription
                   + " 릴리즈 페이지에서 받아 설치하세요.")
            if let page = info.pageURL { NSWorkspace.shared.open(page) }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try UpdateEngine.download(info) }
            DispatchQueue.main.async { [self] in
                switch result {
                case .failure(let error): inform("업데이트를 받지 못했습니다", error.localizedDescription)
                case .success(let staged): pendingInstall = (staged, target)
                    NSApp.terminate(nil)
                    // 여기로 돌아오면 종료가 취소된 것이다.
                    pendingInstall = nil
                    UpdateEngine.discard(staged: staged)
                }
            }
        }
    }

    /// 종료가 확정됐을 때 바꿔 넣을 앱.
    private var pendingInstall: (staged: URL, target: URL)?

    /// applicationWillTerminate 에서 부른다.
    func applicationWillTerminate() {
        guard let p = pendingInstall else { return }
        pendingInstall = nil
        _ = try? UpdateEngine.launchSwap(pid: ProcessInfo.processInfo.processIdentifier, staged: p.staged, target: p.target, relaunch: true)
    }

    private func inform(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
