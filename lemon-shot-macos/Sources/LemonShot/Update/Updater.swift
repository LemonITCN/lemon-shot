import AppKit
import LemonShotCore

/// 自动更新（docs/update.md）：检查 → 后台下载并校验 → 右上角提示 → 「更新并重启」。
/// 清单验签、版本比较、下载地址都在内核（ls_update_*），这里只管网络、文件、状态和界面。
/// 状态只在主线程改，改完发 didChange（关于页、菜单、提示卡片跟着变）。
final class Updater {
    static let shared = Updater()
    static let didChange = Notification.Name("cn.lemonit.shot.updateDidChange")

    /// 清单里本平台的那一项（内核 ls_update_info 转出来的）。
    struct Info {
        var version: String
        var tag: String
        var assetName: String
        var sha256: String
        var size: Int64
        var notes: [String]
        /// 拿到清单的来源序号（安装包先从这里下）。
        var source: Int32
        /// 内核结构（notes 已置空），拼下载地址用。
        var raw: ls_update_info
        /// 清单原始字节与签名：校验通过后存进版本目录，下次启动重新验签后直接进入「已准备好」。
        var manifest: Data
        var signature: String
    }

    /// 不能自动替换的原因（docs/update.md 6）。
    enum Unsupported: String { case dev, location }
    /// 出错原因，对应 update.error.<原因>。
    enum Failure: String, Error { case network, verify, disk, install }

    enum State {
        case idle
        case checking
        case upToDate
        case available(Info, Unsupported)
        case downloading(Info, Int)
        case ready(Info)
        case applying(Info)
        case error(Failure)

        var readyInfo: Info? { if case .ready(let i) = self { return i }; return nil }
        var isBusy: Bool {
            switch self {
            case .checking, .downloading, .applying: return true
            default: return false
            }
        }
    }

    private(set) var state: State = .idle
    /// 诊断模式（--diagnose-update）：不弹卡片、不 toast、不退出应用，日志同时交给 onLog。
    var diagnose = false
    var onLog: ((String) -> Void)?
    /// 后台检查（不改成 checking，例如已准备好时继续看有没有更新的版本）进行中。
    private var fetching = false
    private var downloader: UpdateDownloader?
    private var firstTimer: Timer?
    private var repeatTimer: Timer?
    private var started = false

    static let firstCheckDelay: TimeInterval = 30
    static let checkInterval: TimeInterval = 6 * 3600

    static var currentVersion: String { String(cString: ls_version_full()) }
    static var isRelease: Bool { ls_version_is_release() != 0 }
    /// 更新说明的语言：清单只有 zh-Hans 与 en。
    static var notesLang: String { I18n.lang == "zh-Hans" ? "zh-Hans" : "en" }

    static var websiteURL: URL { URL(string: I18n.lang == "zh-Hans" ? "https://product.lemonit.cn/lemon-shot/" : "https://product.lemonit.cn/lemon-shot/en/")! }
    static var changelogURL: URL {
        URL(string: I18n.lang == "zh-Hans" ? "https://product.lemonit.cn/lemon-shot/changelog/" : "https://product.lemonit.cn/lemon-shot/en/changelog/")!
    }

    // MARK: 启动

    /// 应用启动时调用：刚更新过就提示、恢复上次下好的更新、安排定时检查。
    func start() {
        guard !started else { return }
        started = true
        UpdateFiles.log("启动 \(Updater.currentVersion)（\(Updater.isRelease ? "正式构建" : "开发构建")）\(Bundle.main.bundlePath)")
        announceIfUpdated()
        UpdateFiles.cleanupAfterLaunch(log: log)
        if let reason = UpdateFiles.takeApplyFailure() {
            log("上次替换失败：\(reason)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                Toast.show(L("update.installFailed"), icon: "triangle-alert")
            }
        }
        restorePending(completion: nil)
        let t = Timer(timeInterval: Updater.firstCheckDelay, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.autoCheck()
            let r = Timer(timeInterval: Updater.checkInterval, repeats: true) { [weak self] _ in self?.autoCheck() }
            RunLoop.main.add(r, forMode: .common)
            self.repeatTimer = r
        }
        RunLoop.main.add(t, forMode: .common)
        firstTimer = t
        NotificationCenter.default.addObserver(forName: Settings.didChange, object: nil, queue: .main) { [weak self] n in
            let key = n.userInfo?["key"] as? String ?? ""
            guard key == "update.auto", Settings.shared.bool("update.auto"), let self = self else { return }
            // 刚打开自动更新：还没检查过或上次出错，过几秒查一次
            switch self.state {
            case .idle, .error: DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.autoCheck() }
            default: break
            }
        }
        NotificationCenter.default.addObserver(forName: I18n.didChange, object: nil, queue: .main) { [weak self] _ in
            // 更新说明按界面语言取：换语言后重新解析已下好的清单
            guard let self = self, case .ready = self.state else { return }
            self.restorePending(completion: nil)
        }
    }

    /// state.json 的 lastRunVersion 比自己旧 = 刚更新过：toast update.updated，然后记下自己。
    private func announceIfUpdated() {
        let cur = Updater.currentVersion
        let last = AppState.shared.value("lastRunVersion")?.string
        if let last = last, ls_version_compare(last, cur) < 0 {
            log("已从 \(last) 更新到 \(cur)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Toast.show(L("update.updated", ["version": cur])) }
        }
        if last != cur { AppState.shared.set("lastRunVersion", .string(cur)) }
    }

    /// 更新目录里已有比自己新、校验过的版本（上次下好没装）：重新验签清单、核对 App 后直接进入「已准备好」。
    func restorePending(completion: ((Bool) -> Void)?) {
        guard UpdateInstaller.unsupportedReason() == nil else { completion?(false); return }
        DispatchQueue.global(qos: .utility).async {
            let found = UpdateFiles.findPending(log: self.log)
            DispatchQueue.main.async {
                guard let info = found else { completion?(false); return }
                switch self.state {
                case .downloading, .applying, .checking:
                    completion?(false)
                    return
                case .ready(let cur) where ls_version_compare(cur.version, info.version) > 0:
                    completion?(false)
                    return
                default: break
                }
                self.log("已下载好的 \(info.version) 校验通过")
                self.set(.ready(info))
                completion?(true)
            }
        }
    }

    // MARK: 检查

    private func autoCheck() {
        guard Settings.shared.bool("update.auto") else { return }
        check(manual: false)
    }

    /// 检查更新。manual：菜单「检查更新…」或关于页按钮，结果用 toast 告诉用户；自动检查出错只记日志。
    func check(manual: Bool, completion: (() -> Void)? = nil) {
        if fetching { completion?(); return }
        switch state {
        case .checking, .applying:
            completion?()
            return
        case .downloading:
            if manual { toast(statusText) }
            completion?()
            return
        default: break
        }
        let ready = state.readyInfo
        if ready == nil { set(.checking) }
        fetching = true
        log(manual ? "手动检查" : "自动检查")
        UpdateNet.check(log: log) { [weak self] result in
            guard let self = self else { return }
            self.fetching = false
            self.handle(result, manual: manual, ready: ready)
            completion?()
        }
    }

    private func handle(_ result: UpdateNet.CheckResult, manual: Bool, ready: Info?) {
        switch result {
        case .newer(let info):
            if let r = ready, ls_version_compare(info.version, r.version) <= 0 {
                // 清单还是已下好的那个版本
                if manual && !diagnose { UpdateCardController.shared.showAgain() }
                return
            }
            if let reason = UpdateInstaller.unsupportedReason() {
                log("有新版本 \(info.version)，不能自动替换（\(reason.rawValue)）")
                set(.available(info, reason))
                if manual && !diagnose { UpdateCardController.shared.showAgain() }
                return
            }
            log("有新版本 \(info.version)，开始下载")
            download(info, manual: manual)
        case .current(let v):
            log("已是最新（清单 \(v)）")
            if ready == nil { set(.upToDate) }
            if manual { toast(L("update.status.upToDate")) }
        case .failed(let f):
            log("检查失败：\(f.rawValue)")
            if ready == nil { set(.error(f)) }
            if manual { toast(L("update.status.error", ["reason": L("update.error.\(f.rawValue)")]), icon: "triangle-alert") }
        }
    }

    // MARK: 下载

    private func download(_ info: Info, manual: Bool) {
        let prevReady = state.readyInfo
        set(.downloading(info, 0))
        let d = UpdateDownloader(info: info, log: log)
        downloader = d
        d.onProgress = { [weak self] p in
            guard let self = self, case .downloading(let i, _) = self.state, i.version == info.version else { return }
            self.set(.downloading(i, p))
        }
        d.completion = { [weak self] outcome in
            guard let self = self else { return }
            self.downloader = nil
            switch outcome {
            case .failed(let f):
                self.log("下载失败：\(f.rawValue)")
                if let r = prevReady { self.set(.ready(r)); return }
                self.set(.error(f))
                if manual { self.toast(L("update.status.error", ["reason": L("update.error.\(f.rawValue)")]), icon: "triangle-alert") }
            case .done(let zip):
                self.log("下载完成，核对通过：\(zip.lastPathComponent)")
                DispatchQueue.global(qos: .utility).async {
                    let r = UpdateInstaller.stage(zip: zip, info: info, log: self.log)
                    DispatchQueue.main.async {
                        switch r {
                        case .failure(let f):
                            self.log("解压或签名核对失败：\(f.rawValue)")
                            if let p = prevReady { self.set(.ready(p)); return }
                            self.set(.error(f))
                            if manual { self.toast(L("update.status.error", ["reason": L("update.error.\(f.rawValue)")]), icon: "triangle-alert") }
                        case .success:
                            UpdateFiles.keepOnly(version: info.version, log: self.log)
                            self.log("\(info.version) 已准备好")
                            self.set(.ready(info))
                        }
                    }
                }
            }
        }
        d.start()
    }

    // MARK: 更新并重启

    /// 正在截图、录屏、录音、长截图（docs/update.md 5.4）。
    static var isBusy: Bool {
        CaptureController.shared.isActive || RecordFeature.hasSession || AudioPanelController.shared.isBusy || LongShotSession.current != nil
    }

    /// 卡片、菜单、关于页的「更新并重启」。
    func applyFromUI() {
        guard case .ready(let info) = state else { return }
        if Updater.isBusy {
            Toast.show(L("update.busy"), icon: "triangle-alert")
            return
        }
        apply(info, target: Bundle.main.bundleURL, relaunch: true) { ok in
            // 脚本已拿到权限并在等本进程退出：和「退出 LemonShot」同一条路径
            if ok { NSApp.terminate(nil) }
        }
    }

    /// 交给替换脚本；脚本拿到权限后回调 true（调用方随即退出），取消授权或出错回调 false 并回到「已准备好」。
    func apply(_ info: Info, target: URL, relaunch: Bool, completion: @escaping (Bool) -> Void) {
        set(.applying(info))
        log("开始替换 \(target.path) → \(info.version)")
        UpdateInstaller.apply(info: info, target: target, relaunch: relaunch, log: log) { [weak self] ok in
            guard let self = self else { return }
            if !ok {
                self.log("替换没有开始，留在已准备好")
                self.set(.ready(info))
                self.toast(L("update.installFailed"), icon: "triangle-alert")
            }
            completion(ok)
        }
    }

    // MARK: 状态

    private func set(_ s: State) {
        state = s
        NotificationCenter.default.post(name: Updater.didChange, object: self)
        if !diagnose { UpdateCardController.shared.stateChanged(s) }
    }

    /// 自测：固定状态（不联网）。
    func setForSelfTest(_ s: State) {
        state = s
    }

    /// 关于页、手动检查 toast 用的状态文字。
    var statusText: String { Updater.statusText(state) }

    static func statusText(_ s: State) -> String {
        switch s {
        case .idle: return ""
        case .checking: return L("update.status.checking")
        case .upToDate: return L("update.status.upToDate")
        case .available(let i, _): return L("update.status.available", ["version": i.version])
        case .downloading(let i, let p): return L("update.status.downloading", ["version": i.version, "percent": String(p)])
        case .ready(let i): return L("update.status.ready", ["version": i.version])
        case .applying: return L("update.status.applying")
        case .error(let f): return L("update.status.error", ["reason": L("update.error.\(f.rawValue)")])
        }
    }

    private func toast(_ text: String, icon: String = "circle-check") {
        if diagnose { return }
        Toast.show(text, icon: icon)
    }

    /// 写 update.log；诊断模式同时打印。可在任意线程调用。
    func log(_ s: String) {
        UpdateFiles.log(s)
        if let f = onLog { f(s) }
    }
}
