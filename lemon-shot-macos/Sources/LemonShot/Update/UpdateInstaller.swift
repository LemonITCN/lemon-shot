import AppKit
import Security
import LemonShotCore

/// Mac 的解压、核对与替换（docs/update.md 6「Mac」）。
enum UpdateInstaller {
    static let bundleID = "cn.lemonit.shot"
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    // MARK: 能不能自动替换

    /// nil = 能自动替换。本机/PR 构建或临时签名 = dev；从下载目录直接打开（AppTranslocation）或只读卷上 = location。
    static func unsupportedReason() -> Updater.Unsupported? {
        if !Updater.isRelease || !isCertificateSigned { return .dev }
        let app = Bundle.main.bundleURL
        if app.path.contains("/AppTranslocation/") { return .location }
        if let v = try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]), v.volumeIsReadOnly == true { return .location }
        return nil
    }

    /// 当前进程用证书签名（不是临时签名、没签名）。
    static let isCertificateSigned: Bool = {
        guard let sc = selfStaticCode() else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(sc, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [String: Any] else { return false }
        let flags = (d[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        if flags & SecCodeSignatureFlags.adhoc.rawValue != 0 { return false }
        guard let certs = d[kSecCodeInfoCertificates as String] as? [Any] else { return false }
        return !certs.isEmpty
    }()

    private static func selfStaticCode() -> SecStaticCode? {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let c = code else { return nil }
        var sc: SecStaticCode?
        guard SecCodeCopyStaticCode(c, SecCSFlags(), &sc) == errSecSuccess else { return nil }
        return sc
    }

    /// 当前进程的签名要求（designated requirement）：新 App 必须满足它，屏幕录制等系统授权才会保留。
    static func selfRequirement() -> SecRequirement? {
        guard let sc = selfStaticCode() else { return nil }
        var req: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(sc, SecCSFlags(), &req) == errSecSuccess else { return nil }
        return req
    }

    // MARK: 核对

    /// 核对解压出来的 App：包名、版本号、签名（全部架构、严格、含嵌套代码，满足当前进程的签名要求）。nil = 通过。
    static func verify(app: URL, version: String) -> String? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let d = NSDictionary(contentsOf: plist) else { return "没有 Info.plist" }
        let id = d["CFBundleIdentifier"] as? String ?? ""
        let v = d["CFBundleShortVersionString"] as? String ?? ""
        guard id == bundleID else { return "包名 \(id)" }
        guard v == version else { return "版本号 \(v)，清单 \(version)" }
        guard let req = selfRequirement() else { return "取不到当前进程的签名要求" }
        var sc: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, SecCSFlags(), &sc) == errSecSuccess, let code = sc else { return "读不了签名" }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        var err: Unmanaged<CFError>?
        let st = SecStaticCodeCheckValidityWithErrors(code, flags, req, &err)
        if st != errSecSuccess {
            let msg = err.map { CFErrorCopyDescription($0.takeRetainedValue()) as String } ?? ""
            return "签名不对（\(st)）\(msg)"
        }
        return nil
    }

    /// 解压 zip 到 <版本目录>/stage/ 并核对，通过后去掉隔离属性、存清单、删 zip（后台线程调用）。
    static func stage(zip: URL, info: Updater.Info, log: (String) -> Void) -> Result<URL, Updater.Failure> {
        let vd = UpdateFiles.versionDir(info.version)
        let stageDir = vd.appendingPathComponent("stage", isDirectory: true)
        let app = UpdateFiles.stageApp(info.version)
        try? FileManager.default.removeItem(at: stageDir)
        do {
            try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        } catch {
            return .failure(.disk)
        }
        let (rc, out) = run("/usr/bin/ditto", ["-x", "-k", zip.path, stageDir.path])
        guard rc == 0 else {
            log("解压失败（\(rc)）：\(out)")
            try? FileManager.default.removeItem(at: stageDir)
            return .failure(.verify)
        }
        if let why = verify(app: app, version: info.version) {
            log("新 App 核对没通过：\(why)")
            try? FileManager.default.removeItem(at: stageDir)
            return .failure(.verify)
        }
        _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        guard UpdateFiles.saveManifest(info) else {
            try? FileManager.default.removeItem(at: stageDir)
            return .failure(.disk)
        }
        try? FileManager.default.removeItem(at: zip)
        log("已解压并核对签名：\(app.path)")
        return .success(app)
    }

    /// 跑一个命令等它结束，返回退出码与输出（标准输出 + 标准错误）。
    @discardableResult
    static func run(_ exe: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: 替换

    /// shell 单引号转义。
    static func shq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    /// AppleScript 字符串字面量转义。
    static func asq(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

    private static var statusTimer: Timer?

    /// 写替换脚本并脱离启动，等它拿到权限：回调 true = 脚本已在等本进程退出（调用方随即退出）；
    /// false = 用户取消了管理员密码框或脚本没跑起来（留在「已准备好」）。主线程调用。
    /// target 所在目录不可写（非管理员账号装在 /Applications）时，脚本用 osascript 以管理员身份换。
    static func apply(info: Updater.Info, target: URL, relaunch: Bool, log: @escaping (String) -> Void, completion: @escaping (Bool) -> Void) {
        let fm = FileManager.default
        let oldApp = target.standardizedFileURL
        let newApp = UpdateFiles.stageApp(info.version)
        let oldPath = oldApp.path
        guard oldPath.hasPrefix("/"), oldPath.hasSuffix(".app"), oldPath.count > 5, fm.fileExists(atPath: oldPath) else {
            log("要替换的 App 路径不对：\(oldPath)")
            completion(false)
            return
        }
        guard fm.fileExists(atPath: newApp.path), verify(app: newApp, version: info.version) == nil else {
            log("新 App 不在或核对不过：\(newApp.path)")
            completion(false)
            return
        }
        let parent = oldApp.deletingLastPathComponent().path
        // 挪走目录要能写它的上级目录和它自己（改 ..）
        let admin = access(parent, W_OK) != 0 || access(oldPath, W_OK) != 0
        let dir = UpdateFiles.dir
        let swap = dir.appendingPathComponent("apply-swap.sh")
        let outer = dir.appendingPathComponent("apply.sh")
        let status = UpdateFiles.statusURL
        let backup = dir.appendingPathComponent("old-\(Updater.currentVersion).app")
        let logPath = UpdateFiles.logURL.path
        let pid = ProcessInfo.processInfo.processIdentifier

        let swapScript = """
        #!/bin/sh
        # LemonShot 自动更新：等旧进程退出后换 App（docs/update.md 6）。目录不可写时由 apply.sh 以管理员身份运行。
        PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH
        PID=\(pid)
        OLD=\(shq(oldPath))
        NEW=\(shq(newApp.path))
        BACKUP=\(shq(backup.path))
        LOG=\(shq(logPath))
        STATUS=\(shq(status.path))
        ADMIN=\(admin ? 1 : 0)
        log() { printf '%s [apply] %s\\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
        # 同一个卷直接改名，跨卷 ditto 后删源
        move() {
          if [ "$(stat -f %d "$1")" = "$(stat -f %d "$(dirname "$2")")" ]; then mv "$1" "$2"; else ditto "$1" "$2" && rm -rf "$1"; fi
        }
        echo go > "$STATUS"
        i=0
        while kill -0 "$PID" 2>/dev/null; do
          i=$((i + 1))
          if [ "$i" -gt 200 ]; then log "旧进程 20 秒没退出，没有替换"; exit 2; fi
          sleep 0.1
        done
        rm -rf "$BACKUP"
        if ! move "$OLD" "$BACKUP"; then log "挪走旧版本失败"; exit 1; fi
        if [ "$ADMIN" = 1 ]; then chown -R "$(stat -f %u:%g "$BACKUP")" "$NEW"; fi
        if ! move "$NEW" "$OLD"; then
          log "放入新版本失败，放回旧版本"
          rm -rf "$OLD"
          move "$BACKUP" "$OLD" || log "放回旧版本也失败，旧版本在 $BACKUP"
          exit 1
        fi
        rm -rf "$BACKUP"
        log "已替换 $OLD"
        exit 0

        """
        let elevate = "do shell script \"/bin/sh \" & quoted form of \(asq(swap.path)) with administrator privileges"
        let outerScript = """
        #!/bin/sh
        # LemonShot 自动更新：替换 App 的外层脚本（docs/update.md 6）。由 LemonShot 脱离启动，不随它退出。
        PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH
        trap '' HUP INT TERM
        SWAP=\(shq(swap.path))
        TARGET=\(shq(oldPath))
        VERDIR=\(shq(UpdateFiles.versionDir(info.version).path))
        LOG=\(shq(logPath))
        STATUS=\(shq(status.path))
        FAILED=\(shq(UpdateFiles.failedURL.path))
        LSREGISTER=\(shq(lsregister))
        ADMIN=\(admin ? 1 : 0)
        RELAUNCH=\(relaunch ? 1 : 0)
        log() { printf '%s [apply] %s\\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
        if [ "$ADMIN" = 1 ]; then
          log "目录不可写，请求管理员权限"
          osascript -e \(shq(elevate)) >> "$LOG" 2>&1
          RC=$?
        else
          /bin/sh "$SWAP"
          RC=$?
        fi
        if [ "$(cat "$STATUS" 2>/dev/null)" != go ]; then
          echo cancelled > "$STATUS"
          log "没有拿到管理员权限（$RC），没有替换"
          exit 1
        fi
        if [ "$RC" = 0 ]; then
          rm -rf "$VERDIR"
          if [ "$RELAUNCH" = 1 ]; then
            "$LSREGISTER" -f "$TARGET" >/dev/null 2>&1
            open "$TARGET" || log "打开新版本失败"
          fi
          log "替换完成"
        else
          log "替换失败（$RC）"
          echo install > "$FAILED"
          if [ "$RELAUNCH" = 1 ] && [ -d "$TARGET" ]; then open "$TARGET"; fi
        fi
        exit 0

        """
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(swapScript.utf8).write(to: swap, options: .atomic)
            try Data(outerScript.utf8).write(to: outer, options: .atomic)
            // 先由本用户建好状态文件和日志：管理员身份写进去时属主不变，之后本用户还能改、能删
            try Data("wait\n".utf8).write(to: status, options: .atomic)
            try? fm.removeItem(at: UpdateFiles.failedURL)
        } catch {
            log("写替换脚本失败：\(error.localizedDescription)")
            completion(false)
            return
        }
        log("替换脚本：\(outer.path)（\(admin ? "需要管理员权限" : "直接替换")，进程 \(pid)）")
        guard spawnDetached("/bin/sh", [outer.path]) else {
            log("启动替换脚本失败")
            completion(false)
            return
        }
        // 等脚本写 go（拿到权限、开始等本进程退出）或 cancelled；管理员密码框最多等 5 分钟
        let started = Date()
        statusTimer?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { timer in
            let s = (try? String(contentsOf: status, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var result: Bool?
            if s == "go" { result = true } else if s == "cancelled" { result = false } else if Date().timeIntervalSince(started) > 300 { result = false }
            guard let r = result else { return }
            timer.invalidate()
            statusTimer = nil
            completion(r)
        }
        RunLoop.main.add(t, forMode: .common)
        statusTimer = t
    }

    /// 脱离启动：新会话（POSIX_SPAWN_SETSID），本进程退出、launchd 收拾本应用的进程组时都不受影响；标准输入输出接 /dev/null。
    static func spawnDetached(_ exe: String, _ args: [String]) -> Bool {
        func attempt(setsid: Bool) -> Int32 {
            var attr: posix_spawnattr_t? = nil
            var fa: posix_spawn_file_actions_t? = nil
            posix_spawnattr_init(&attr)
            posix_spawn_file_actions_init(&fa)
            defer {
                posix_spawnattr_destroy(&attr)
                posix_spawn_file_actions_destroy(&fa)
            }
            var flags = Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
            if setsid { flags |= Int32(POSIX_SPAWN_SETSID) }
            posix_spawnattr_setflags(&attr, Int16(flags))
            posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0)
            posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
            let argv: [UnsafeMutablePointer<CChar>?] = ([exe] + args).map { strdup($0) } + [nil]
            defer { for p in argv { free(p) } }
            var pid: pid_t = 0
            let rc = posix_spawn(&pid, exe, &fa, &attr, argv, environ)
            if rc == 0 {
                // 收尸，免得留僵尸进程（本进程多半先退出）
                DispatchQueue.global(qos: .background).async { var st: Int32 = 0; waitpid(pid, &st, 0) }
            }
            return rc
        }
        if attempt(setsid: true) == 0 { return true }
        return attempt(setsid: false) == 0
    }
}
