import Foundation
import LemonShotCore

/// 更新的网络部分（docs/update.md 3）：URLSession（ephemeral，不走缓存，跟随跳转），
/// User-Agent `LemonShot/<版本> (macOS <系统版本>)`。来源顺序与地址由内核给（ls_update_source_count / ls_update_url）。
enum UpdateNet {
    static let userAgent: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "LemonShot/\(Updater.currentVersion) (macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion))"
    }()

    static func configuration(requestTimeout: TimeInterval, resourceTimeout: TimeInterval) -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.timeoutIntervalForRequest = requestTimeout
        c.timeoutIntervalForResource = resourceTimeout
        c.httpAdditionalHeaders = ["User-Agent": userAgent]
        return c
    }

    /// 取清单用（几 KB）。
    private static let session = URLSession(configuration: configuration(requestTimeout: 30, resourceTimeout: 60))

    // MARK: 地址

    static func url(source: Int32, kind: Int32, info: ls_update_info? = nil) -> URL? {
        let p: UnsafeMutablePointer<CChar>?
        if var i = info {
            p = withUnsafePointer(to: &i) { ls_update_url(source, kind, $0) }
        } else {
            p = ls_update_url(source, kind, nil)
        }
        guard let s = p else { return nil }
        defer { ls_free(s) }
        return URL(string: String(cString: s))
    }

    // MARK: 清单

    /// 定长 C 字符数组（导入成元组）转 String。
    static func cString<T>(_ field: T) -> String {
        var f = field
        return withUnsafeBytes(of: &f) { raw in
            let n = raw.firstIndex(of: 0) ?? raw.count
            return String(decoding: UnsafeRawBufferPointer(rebasing: raw[0..<n]), as: UTF8.self)
        }
    }

    /// 交给内核验签解析。返回 ls_update_parse 的结果码与（NEWER / CURRENT 时的）清单信息。
    static func parse(manifest: Data, signature: String, source: Int32) -> (Int32, Updater.Info?) {
        var raw = ls_update_info()
        let sig = signature.trimmingCharacters(in: .whitespacesAndNewlines)
        let code: Int32 = manifest.withUnsafeBytes { buf in
            ls_update_parse(buf.baseAddress, buf.count, sig, nil, Updater.currentVersion, "macos", Updater.notesLang, &raw)
        }
        let notesText = raw.notes.map { String(cString: $0) } ?? ""
        ls_update_info_free(&raw)
        guard code == Int32(LS_UPDATE_NEWER) || code == Int32(LS_UPDATE_CURRENT) else { return (code, nil) }
        let info = Updater.Info(
            version: cString(raw.version), tag: cString(raw.tag), assetName: cString(raw.asset_name), sha256: cString(raw.asset_sha256),
            size: raw.asset_size, notes: notesText.split(separator: "\n").map(String.init).filter { !$0.isEmpty },
            source: source, raw: raw, manifest: manifest, signature: sig)
        return (code, info)
    }

    enum CheckResult {
        case newer(Updater.Info)
        /// 清单版本不比自己新（或清单里没有本平台的安装包）
        case current(String)
        case failed(Updater.Failure)
    }

    /// 依次试各来源：取 latest.json 与 latest.json.sig 交给内核；验签不过或连不上就换下一个。回调在主线程。
    static func check(log: @escaping (String) -> Void, completion: @escaping (CheckResult) -> Void) {
        let count = ls_update_source_count()
        var sawNetwork = false
        func attempt(_ src: Int32) {
            guard src < count else {
                DispatchQueue.main.async { completion(.failed(sawNetwork ? .network : .verify)) }
                return
            }
            guard let mu = url(source: src, kind: Int32(LS_UPDATE_URL_MANIFEST)), let su = url(source: src, kind: Int32(LS_UPDATE_URL_SIGNATURE)) else {
                attempt(src + 1)
                return
            }
            get(mu) { manifest, err1 in
                guard let manifest = manifest else {
                    log("来源 \(src) 取清单失败：\(mu.absoluteString)（\(err1 ?? "")）")
                    sawNetwork = true
                    attempt(src + 1)
                    return
                }
                get(su) { sigData, err2 in
                    guard let sigData = sigData else {
                        log("来源 \(src) 取签名失败：\(su.absoluteString)（\(err2 ?? "")）")
                        sawNetwork = true
                        attempt(src + 1)
                        return
                    }
                    let sig = String(decoding: sigData, as: UTF8.self)
                    let (code, info) = parse(manifest: manifest, signature: sig, source: src)
                    switch code {
                    case Int32(LS_UPDATE_NEWER):
                        log("来源 \(src) 清单验签通过：\(info!.version)（\(mu.absoluteString)）")
                        DispatchQueue.main.async { completion(.newer(info!)) }
                    case Int32(LS_UPDATE_CURRENT):
                        DispatchQueue.main.async { completion(.current(info!.version)) }
                    case Int32(LS_UPDATE_NO_ASSET):
                        log("来源 \(src) 清单里没有 macOS 安装包")
                        DispatchQueue.main.async { completion(.current("")) }
                    default:
                        log("来源 \(src) 清单验签或格式不对（\(code)）：\(mu.absoluteString)")
                        attempt(src + 1)
                    }
                }
            }
        }
        attempt(0)
    }

    /// GET，只认 200。回调在 URLSession 的线程。
    private static func get(_ url: URL, completion: @escaping (Data?, String?) -> Void) {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        r.httpMethod = "GET"
        session.dataTask(with: r) { data, resp, err in
            if let e = err { completion(nil, e.localizedDescription); return }
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let d = data else { completion(nil, "HTTP \(status)"); return }
            completion(d, nil)
        }.resume()
    }
}

/// 下载安装包（docs/update.md 3）：先从拿到清单的来源下，失败再按顺序试其他来源。
/// 写到 <版本目录>/<文件名>.part，60 秒没有新数据算卡住换来源（URLSession 的 timeoutIntervalForRequest 就是两次收到数据之间的超时）；
/// 下完核对大小和 SHA-256（内核 ls_sha256），对了才改名去掉 .part，不对就删掉。
final class UpdateDownloader: NSObject, URLSessionDataDelegate {
    enum Outcome {
        case done(URL)
        case failed(Updater.Failure)
    }

    let info: Updater.Info
    var onProgress: ((Int) -> Void)?
    var completion: ((Outcome) -> Void)?
    private let log: (String) -> Void
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.name = "cn.lemonit.shot.update.download"
        return q
    }()
    private var session: URLSession?
    private var sources: [Int32]
    private var handle: FileHandle?
    private var received: Int64 = 0
    private var lastPercent = -1
    private var httpError: String?
    private var writeError = false
    private var oversize = false
    private var sawVerify = false
    private var finished = false

    static let stallTimeout: TimeInterval = 60

    var versionDir: URL { UpdateFiles.versionDir(info.version) }
    var partURL: URL { versionDir.appendingPathComponent(info.assetName + ".part") }
    var finalURL: URL { versionDir.appendingPathComponent(info.assetName) }

    init(info: Updater.Info, log: @escaping (String) -> Void) {
        self.info = info
        self.log = log
        let n = ls_update_source_count()
        var order: [Int32] = [info.source]
        for i in 0..<n where i != info.source { order.append(i) }
        sources = order
        super.init()
        session = URLSession(configuration: UpdateNet.configuration(requestTimeout: UpdateDownloader.stallTimeout, resourceTimeout: 3 * 3600),
                             delegate: self, delegateQueue: queue)
    }

    func start() {
        queue.addOperation { [self] in next() }
    }

    private func next() {
        guard !sources.isEmpty else {
            finish(.failed(sawVerify ? .verify : .network))
            return
        }
        let src = sources.removeFirst()
        guard let url = UpdateNet.url(source: src, kind: Int32(LS_UPDATE_URL_ASSET), info: info.raw) else { next(); return }
        do {
            try FileManager.default.createDirectory(at: versionDir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: partURL)
            guard FileManager.default.createFile(atPath: partURL.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            handle = try FileHandle(forWritingTo: partURL)
        } catch {
            log("建不了下载文件 \(partURL.path)：\(error.localizedDescription)")
            finish(.failed(.disk))
            return
        }
        received = 0
        lastPercent = -1
        httpError = nil
        writeError = false
        oversize = false
        log("从来源 \(src) 下载 \(url.absoluteString)")
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: UpdateDownloader.stallTimeout)
        r.httpMethod = "GET"
        session?.dataTask(with: r).resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            httpError = "HTTP \(status)"
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let h = handle else { return }
        if #available(macOS 10.15.4, *) {
            do { try h.write(contentsOf: data) } catch {
                writeError = true
                dataTask.cancel()
                return
            }
        } else {
            h.write(data)
        }
        received += Int64(data.count)
        if received > info.size {
            // 比清单说的大：不是我们发的那个文件，不用再下了
            oversize = true
            dataTask.cancel()
            return
        }
        let p = info.size > 0 ? Int(received * 100 / info.size) : 0
        if p != lastPercent {
            lastPercent = p
            let cb = onProgress
            DispatchQueue.main.async { cb?(p) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if #available(macOS 10.15, *) { try? handle?.close() } else { handle?.closeFile() }
        handle = nil
        if writeError {
            log("写下载文件失败")
            try? FileManager.default.removeItem(at: partURL)
            finish(.failed(.disk))
            return
        }
        if oversize {
            log("比清单说的大（\(info.size) 字节），换来源")
            sawVerify = true
            try? FileManager.default.removeItem(at: partURL)
            next()
            return
        }
        if httpError != nil || error != nil {
            log("下载失败：\(httpError ?? error?.localizedDescription ?? "")，已收到 \(received) 字节")
            try? FileManager.default.removeItem(at: partURL)
            next()
            return
        }
        // 核对大小与 SHA-256（整个文件读进内存，最大 20 MB 级）
        guard received == info.size, let data = try? Data(contentsOf: partURL), Int64(data.count) == info.size else {
            log("大小不对：收到 \(received)，清单 \(info.size)")
            sawVerify = true
            try? FileManager.default.removeItem(at: partURL)
            next()
            return
        }
        var digest = [UInt8](repeating: 0, count: 32)
        data.withUnsafeBytes { ls_sha256($0.baseAddress, $0.count, &digest) }
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        guard hex == info.sha256.lowercased() else {
            log("SHA-256 不对：\(hex)，清单 \(info.sha256)")
            sawVerify = true
            try? FileManager.default.removeItem(at: partURL)
            next()
            return
        }
        do {
            try? FileManager.default.removeItem(at: finalURL)
            try FileManager.default.moveItem(at: partURL, to: finalURL)
        } catch {
            log("改名失败：\(error.localizedDescription)")
            finish(.failed(.disk))
            return
        }
        finish(.done(finalURL))
    }

    private func finish(_ o: Outcome) {
        guard !finished else { return }
        finished = true
        if case .failed = o, !FileManager.default.fileExists(atPath: versionDir.appendingPathComponent("stage").path) {
            // 没下成：不留空的版本目录
            try? FileManager.default.removeItem(at: versionDir)
        }
        session?.finishTasksAndInvalidate()
        session = nil
        let cb = completion
        DispatchQueue.main.async { cb?(o) }
    }
}
