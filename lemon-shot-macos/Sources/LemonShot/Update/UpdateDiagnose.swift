import AppKit
import LemonShotCore

/// 无界面的自动更新诊断（端到端测试用，见 docs/testing.md「Mac 自动更新端到端」）：
///   LemonShot --diagnose-update [--apply <App 路径>] [--no-relaunch]
/// 走和菜单「检查更新…」同一套代码：（先看更新目录里有没有上次下好的）检查 → 下载 → 核对 → 解压验签 →（--apply）替换。
/// 来源、公钥、更新目录可用环境变量 LEMONSHOT_UPDATE_BASE / LEMONSHOT_UPDATE_PUBKEY / LEMONSHOT_UPDATE_DIR 指到测试环境。
/// --apply：把 <App 路径> 换成新版本（替换脚本等本进程退出后动手）；--no-relaunch：换完不登记、不打开。
/// 退出码：0 新版本已下载并核对（--apply 时替换脚本已接手），2 已是最新，1 出错或不能自动替换。
enum UpdateDiagnose {
    static func run(args: [String], finish: @escaping (Int32) -> Void) {
        func arg(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        let applyPath = arg("--apply")
        let relaunch = !args.contains("--no-relaunch")
        let env = ProcessInfo.processInfo.environment
        func out(_ s: String) { print(s); fflush(stdout) }

        let u = Updater.shared
        u.diagnose = true
        u.onLog = { out("  · " + $0) }

        out("版本：\(Updater.currentVersion)（\(Updater.isRelease ? "正式构建" : "开发构建")）")
        out("应用：\(Bundle.main.bundlePath)")
        out("证书签名：\(UpdateInstaller.isCertificateSigned ? "是" : "否")")
        out("能自动替换：\(UpdateInstaller.unsupportedReason().map { "否（\($0.rawValue)）" } ?? "是")")
        out("更新目录：\(UpdateFiles.dir.path)")
        out("User-Agent：\(UpdateNet.userAgent)")
        if let b = env["LEMONSHOT_UPDATE_BASE"], !b.isEmpty { out("测试来源：\(b)（公钥 \(env["LEMONSHOT_UPDATE_PUBKEY"]?.isEmpty == false ? "用环境变量" : "用内置")）") }
        for i in 0..<ls_update_source_count() {
            out("来源 \(i)：\(UpdateNet.url(source: i, kind: Int32(LS_UPDATE_URL_MANIFEST))?.absoluteString ?? "-")")
        }
        if let p = applyPath { out("替换目标：\(p)（\(relaunch ? "换完登记并打开" : "换完不打开")）") }

        UpdateFiles.cleanupAfterLaunch(log: u.log)
        var lastTen = -1
        var applied = false
        var observer: NSObjectProtocol?

        func done(_ code: Int32) {
            if let o = observer { NotificationCenter.default.removeObserver(o) }
            observer = nil
            finish(code)
        }

        func ready(_ info: Updater.Info) {
            out("已准备好：\(info.version) → \(UpdateFiles.stageApp(info.version).path)")
            for n in info.notes { out("  说明：\(n)") }
            guard let p = applyPath else { done(0); return }
            guard !applied else { return }
            applied = true
            u.apply(info, target: URL(fileURLWithPath: p), relaunch: relaunch) { ok in
                out(ok ? "替换脚本已接手，本进程退出后开始替换（结果看 update.log）" : "替换没有开始")
                done(ok ? 0 : 1)
            }
        }

        func onState() {
            switch u.state {
            case .checking: out("检查中…")
            case .downloading(let i, let p):
                if p / 10 != lastTen { lastTen = p / 10; out("下载 \(i.version)：\(p)%") }
            case .upToDate: out("已是最新"); done(2)
            case .available(let i, let r): out("有新版本 \(i.version)，但不能自动替换（\(r.rawValue)）"); done(1)
            case .error(let f): out("出错：\(f.rawValue)"); done(1)
            case .ready(let i): ready(i)
            case .applying: out("替换中…")
            case .idle: break
            }
        }

        u.restorePending { restored in
            if restored, let i = u.state.readyInfo {
                out("更新目录里已有下好并核对过的版本")
                ready(i)
                return
            }
            observer = NotificationCenter.default.addObserver(forName: Updater.didChange, object: nil, queue: .main) { _ in onState() }
            u.check(manual: true)
        }
    }
}
