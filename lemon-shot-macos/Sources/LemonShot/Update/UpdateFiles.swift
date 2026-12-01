import Foundation
import LemonShotCore

/// 更新目录（docs/update.md 3）：~/Library/Caches/LemonShot/updates.noindex/
///   update.log                      日志（超过 256 KB 清空重写）
///   <版本>/<安装包>.part → <安装包>  下载中 / 下完核对通过（解压后删掉）
///   <版本>/stage/LemonShot.app      解压并核对过签名的新 App
///   <版本>/latest.json(.sig)        对应的清单与签名（下次启动重新验签）
///   apply.sh、apply-swap.sh、apply-status、apply-failed  替换脚本与它和应用之间的约定文件
/// .noindex 免得聚焦把解压出来的 App 登记成第二个 LemonShot。
/// 环境变量 LEMONSHOT_UPDATE_DIR 可改到别处（端到端测试用，免得碰到本机真正的更新目录）。
enum UpdateFiles {
    static let dir: URL = {
        if let e = ProcessInfo.processInfo.environment["LEMONSHOT_UPDATE_DIR"], !e.isEmpty {
            return URL(fileURLWithPath: (e as NSString).expandingTildeInPath, isDirectory: true)
        }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches")
        return caches.appendingPathComponent("LemonShot/updates.noindex", isDirectory: true)
    }()

    static var logURL: URL { dir.appendingPathComponent("update.log") }
    static var statusURL: URL { dir.appendingPathComponent("apply-status") }
    static var failedURL: URL { dir.appendingPathComponent("apply-failed") }
    static func versionDir(_ v: String) -> URL { dir.appendingPathComponent(v, isDirectory: true) }
    static func stageApp(_ v: String) -> URL { versionDir(v).appendingPathComponent("stage/LemonShot.app", isDirectory: true) }

    static func ensureDir() -> Bool {
        (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil
    }

    // MARK: 日志

    private static let logLock = NSLock()
    static let logLimit = 256 * 1024

    static func log(_ s: String) {
        logLock.lock()
        defer { logLock.unlock() }
        guard ensureDir() else { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = Data("\(f.string(from: Date())) \(s)\n".utf8)
        let path = logURL.path
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
        if size + line.count > logLimit || !FileManager.default.fileExists(atPath: path) {
            try? line.write(to: logURL, options: .atomic)
            return
        }
        guard let h = try? FileHandle(forWritingTo: logURL) else { return }
        h.seekToEndOfFile()
        h.write(line)
        h.closeFile()
    }

    // MARK: 清理

    /// 版本目录名只许数字和点。
    static func isVersionName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 30 && s.allSatisfy { $0 == "." || ($0 >= "0" && $0 <= "9") }
    }

    private static func entries() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    }

    /// 启动时：删掉不比自己新的版本目录、旧 App 备份和上次留下的脚本（apply-failed 留给 takeApplyFailure）。
    static func cleanupAfterLaunch(log: (String) -> Void) {
        let cur = Updater.currentVersion
        let me = Bundle.main.bundleURL.standardizedFileURL.path
        for u in entries() {
            let name = u.lastPathComponent
            var remove = false
            if isVersionName(name) {
                remove = ls_version_compare(name, cur) <= 0
            } else if name.hasPrefix("old-") && name.hasSuffix(".app") {
                remove = u.standardizedFileURL.path != me
            } else if name == "apply.sh" || name == "apply-swap.sh" || name == "apply-status" {
                remove = true
            }
            if remove {
                do { try FileManager.default.removeItem(at: u) } catch { log("删不掉 \(name)：\(error.localizedDescription)") }
            }
        }
    }

    /// 上次替换失败（替换脚本留下的 apply-failed）：取出原因并删掉标记。
    static func takeApplyFailure() -> String? {
        guard let d = try? Data(contentsOf: failedURL) else { return nil }
        try? FileManager.default.removeItem(at: failedURL)
        return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 只留这个版本的目录，其他版本目录删掉。
    static func keepOnly(version: String, log: (String) -> Void) {
        for u in entries() where isVersionName(u.lastPathComponent) && u.lastPathComponent != version {
            do { try FileManager.default.removeItem(at: u) } catch { log("删不掉 \(u.lastPathComponent)：\(error.localizedDescription)") }
        }
    }

    // MARK: 上次下好的更新

    /// 找比自己新、清单验签通过、App 核对通过的最新版本（后台线程调用）。不合格的目录删掉。
    static func findPending(log: (String) -> Void) -> Updater.Info? {
        let cur = Updater.currentVersion
        let versions = entries().map { $0.lastPathComponent }
            .filter { isVersionName($0) && ls_version_compare($0, cur) > 0 }
            .sorted { ls_version_compare($0, $1) > 0 }
        for v in versions {
            let vd = versionDir(v)
            let app = stageApp(v)
            guard FileManager.default.fileExists(atPath: app.path) else { continue }  // 还没下完：下次检查时重下
            guard let manifest = try? Data(contentsOf: vd.appendingPathComponent("latest.json")),
                  let sig = try? String(contentsOf: vd.appendingPathComponent("latest.json.sig"), encoding: .utf8) else {
                log("\(v) 缺清单，删掉")
                try? FileManager.default.removeItem(at: vd)
                continue
            }
            let (code, info) = UpdateNet.parse(manifest: manifest, signature: sig, source: 0)
            guard code == Int32(LS_UPDATE_NEWER), let i = info, i.version == v else {
                log("\(v) 的清单验签没通过（\(code)），删掉")
                try? FileManager.default.removeItem(at: vd)
                continue
            }
            if let why = UpdateInstaller.verify(app: app, version: v) {
                log("\(v) 的 App 核对没通过：\(why)，删掉")
                try? FileManager.default.removeItem(at: vd)
                continue
            }
            return i
        }
        return nil
    }

    /// 清单与签名存进版本目录（解压核对都通过后才写，有它们 + stage 里的 App = 已准备好）。
    static func saveManifest(_ info: Updater.Info) -> Bool {
        let vd = versionDir(info.version)
        do {
            try info.manifest.write(to: vd.appendingPathComponent("latest.json"), options: .atomic)
            try Data(info.signature.utf8).write(to: vd.appendingPathComponent("latest.json.sig"), options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
