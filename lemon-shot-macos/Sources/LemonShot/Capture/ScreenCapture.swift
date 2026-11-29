import AppKit
@_weakLinked import ScreenCaptureKit
import LemonShotCore

/// 系统捕获（spec 2.1）：每屏冻结画面、窗口列表、单个窗口。
/// macOS 14+ 用 SCScreenshotManager；11–13 用 CGWindowListCreateImage（SDK 已标为不可用，运行时 dlsym 取）。
enum ScreenCapture {
    struct WindowInfo {
        var id: CGWindowID
        /// 全局坐标（主屏左上角为原点，y 向下）。
        var frame: CGRect
        var layer: Int
        var owner: String
        var pid: pid_t
        /// 菜单栏、程序坞：能选中，但不当成窗口截图（不加圆角阴影，「截取光标下窗口」也跳过）
        var isSystemBar = false
    }

    static func displayID(_ screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    /// 显示器的稳定标识（上次区域按它存）。
    static func displayKey(_ id: CGDirectDisplayID) -> String {
        if let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(), let s = CFUUIDCreateString(nil, u) as String? { return s }
        return "display-\(id)"
    }

    static func screen(at p: CGPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main
    }

    // MARK: 窗口列表

    /// 截图层能悬停选中的窗口，按 z 序从上到下：普通窗口、浮动窗口、菜单栏图标弹出的面板、菜单、通知等
    /// （0 ≤ 层级 < 屏保层级），也包括本应用自己的偏好设置、贴图、识别结果等窗口（截图层此时还没出来）。
    /// 不要的：桌面小组件（负层级）、系统盖满整块屏的透明遮罩（非普通层且盖住整屏，如程序坞、台前调度的整屏窗口）、
    /// WindowServer 自己的窗口（菜单栏除外）、纯后台进程在非普通层的窗口、本应用不接收鼠标的浮层（录屏边框等）、透明或太小的窗口。
    /// 只在主线程调用（读 NSScreen 与本应用的窗口）。
    static func windowList() -> [WindowInfo] {
        guard let arr = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        let topLevel = Int(CGWindowLevelForKey(.screenSaverWindow))
        let displays = NSScreen.screens.map { CGDisplayBounds(displayID($0)) }
        func coversDisplay(_ r: CGRect) -> Bool {
            displays.contains { d in
                let i = r.intersection(d)
                return !i.isNull && i.width * i.height >= d.width * d.height * 0.95
            }
        }
        // 非普通层的窗口只认前台应用与菜单栏应用的（菜单栏图标弹出的面板、菜单等）；纯后台进程挂在高层的多是看不见的浮层
        var dockPids = Set<pid_t>(), uiPids = Set<pid_t>()
        for app in NSWorkspace.shared.runningApplications {
            if app.bundleIdentifier == "com.apple.dock" { dockPids.insert(app.processIdentifier) }
            if app.activationPolicy != .prohibited { uiPids.insert(app.processIdentifier) }
        }
        var out: [WindowInfo] = []
        for d in arr {
            guard let num = d[kCGWindowNumber as String] as? NSNumber,
                  let layer = (d[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let bd = d[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bd) else { continue }
            let pid = (d[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            let owner = d[kCGWindowOwnerName as String] as? String ?? ""
            let name = d[kCGWindowName as String] as? String ?? ""
            let alpha = (d[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let id = CGWindowID(num.uint32Value)
            if alpha <= 0.01 || rect.width < 24 || rect.height < 16 { continue }
            guard layer >= 0, layer < topLevel else { continue }
            if layer != 0 && coversDisplay(rect) { continue }
            let menubar = owner == "Window Server" && name == "Menubar"
            if owner == "Window Server" && !menubar { continue }
            if layer != 0 && !menubar && !dockPids.contains(pid) && !uiPids.contains(pid) { continue }
            if pid == me {
                // 本应用：只要看得见、接收鼠标的窗口（偏好设置、贴图等），截图层和录屏浮层不要
                guard let w = NSApp.window(withWindowNumber: Int(id)), w.isVisible, !w.ignoresMouseEvents, !(w is CapturePanel) else { continue }
            }
            out.append(WindowInfo(id: id, frame: rect, layer: layer, owner: owner, pid: pid, isSystemBar: menubar || dockPids.contains(pid)))
        }
        return out
    }

    /// 光标下最上层的窗口（菜单栏、程序坞除外）。
    static func windowUnderCursor() -> WindowInfo? {
        let m = NSEvent.mouseLocation
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let p = CGPoint(x: m.x, y: primaryH - m.y)
        return windowList().first { !$0.isSystemBar && $0.frame.contains(p) }
    }

    // MARK: 截屏

    private typealias CreateImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    private static let legacyCreateImage: CreateImageFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(sym, to: CreateImageFn.self)
    }()

    private static func legacyImage(_ rect: CGRect, list: UInt32, window: CGWindowID, options: UInt32) -> CGImage? {
        legacyCreateImage?(rect, list, window, options)?.takeRetainedValue()
    }

    /// 每块屏的冻结画面（像素分辨率）。完成回调在主线程。
    static func captureScreens(_ screens: [NSScreen], cursor: Bool, completion: @escaping ([CGDirectDisplayID: CGImage]) -> Void) {
        if #available(macOS 14.0, *) {
            // NSScreen 只在主线程读：先算好每屏的编号与像素尺寸
            let targets = screens.map { (displayID($0), CGSize(width: $0.frame.width * $0.backingScaleFactor, height: $0.frame.height * $0.backingScaleFactor)) }
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
                guard let content = content else {
                    DispatchQueue.main.async { completion(legacyScreens(screens, cursor: cursor)) }
                    return
                }
                let group = DispatchGroup()
                let lock = NSLock()
                var results: [CGDirectDisplayID: CGImage] = [:]
                for (id, size) in targets {
                    guard let display = content.displays.first(where: { $0.displayID == id }) else { continue }
                    let filter = SCContentFilter(display: display, excludingWindows: [])
                    let cfg = SCStreamConfiguration()
                    cfg.width = Int(size.width)
                    cfg.height = Int(size.height)
                    cfg.showsCursor = cursor
                    cfg.captureResolution = .best
                    cfg.pixelFormat = kCVPixelFormatType_32BGRA
                    group.enter()
                    SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { img, _ in
                        if let img = img { lock.lock(); results[id] = img; lock.unlock() }
                        group.leave()
                    }
                }
                group.notify(queue: .main) {
                    if results.count < screens.count {
                        let legacy = legacyScreens(screens.filter { results[displayID($0)] == nil }, cursor: cursor)
                        results.merge(legacy) { a, _ in a }
                    }
                    completion(results)
                }
            }
        } else {
            completion(legacyScreens(screens, cursor: cursor))
        }
    }

    private static func legacyScreens(_ screens: [NSScreen], cursor: Bool) -> [CGDirectDisplayID: CGImage] {
        var out: [CGDirectDisplayID: CGImage] = [:]
        for s in screens {
            let id = displayID(s)
            // kCGWindowListOptionOnScreenOnly = 1，kCGWindowImageBestResolution = 8
            guard var img = legacyImage(CGDisplayBounds(id), list: 1, window: 0, options: 8) else { continue }
            if cursor, let withCursor = drawCursor(on: img, screen: s) { img = withCursor }
            out[id] = img
        }
        return out
    }

    /// 老系统的截屏不带光标：按设置把当前光标画上去。
    private static func drawCursor(on img: CGImage, screen: NSScreen) -> CGImage? {
        guard let cur = NSCursor.currentSystem, let cgCur = cur.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = CGFloat(img.width) / screen.frame.width
        let m = NSEvent.mouseLocation
        let lx = m.x - screen.frame.minX, ly = screen.frame.maxY - m.y
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0, space: img.colorSpace ?? Theme.sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        let size = cur.image.size
        let r = CGRect(x: (lx - cur.hotSpot.x) * scale, y: CGFloat(img.height) - (ly - cur.hotSpot.y + size.height) * scale, width: size.width * scale, height: size.height * scale)
        ctx.draw(cgCur, in: r)
        return ctx.makeImage()
    }

    /// 截一个窗口在某块屏上的部分：屏幕上只画这一个窗口（不带它的子窗口、不带别的窗口、不带阴影），窗口外透明。
    /// 返回的画面精确覆盖 region（CG 全局坐标 = 窗口框与这块屏的交集），1 逻辑点 = 屏幕倍率个像素，不缩放。
    /// 不用 desktopIndependentWindow：它会把窗口的子窗口（如 Chromium 系浏览器顶部比主窗口宽的工具栏条窗口）一起截进来，
    /// 再整体缩小塞进按主窗口框给的输出尺寸，画面与窗口框对不上（标注错位、右边空一条）。
    /// display 为 nil 时取与窗口重叠最多的屏。完成回调在主线程；拿不到时画面为 nil。
    static func captureWindow(_ id: CGWindowID, frame: CGRect, display: CGDirectDisplayID? = nil, completion: @escaping (CGImage?, CGRect) -> Void) {
        func pickDisplay(_ ids: [(CGDirectDisplayID, CGRect)], _ f: CGRect) -> (CGDirectDisplayID, CGRect)? {
            if let d = display, let hit = ids.first(where: { $0.0 == d }) { return hit }
            return ids.max { a, b in
                let ia = a.1.intersection(f), ib = b.1.intersection(f)
                return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
            }
        }
        if #available(macOS 14.0, *) {
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
                guard let content = content, let w = content.windows.first(where: { $0.windowID == id }),
                      let (did, dframe) = pickDisplay(content.displays.map { ($0.displayID, $0.frame) }, w.frame),
                      let scd = content.displays.first(where: { $0.displayID == did }) else {
                    DispatchQueue.main.async { legacyWindow(id, frame: frame, display: display, completion: completion) }
                    return
                }
                let region = w.frame.intersection(dframe)
                guard !region.isNull, region.width >= 1, region.height >= 1 else {
                    DispatchQueue.main.async { completion(nil, .null) }
                    return
                }
                let filter = SCContentFilter(display: scd, including: [w])
                let scale = CGFloat(filter.pointPixelScale)
                let cfg = SCStreamConfiguration()
                cfg.sourceRect = region.offsetBy(dx: -dframe.minX, dy: -dframe.minY)
                cfg.width = Int((region.width * scale).rounded())
                cfg.height = Int((region.height * scale).rounded())
                cfg.backgroundColor = CGColor.clear
                cfg.ignoreShadowsDisplay = true
                cfg.showsCursor = false
                cfg.captureResolution = .best
                cfg.pixelFormat = kCVPixelFormatType_32BGRA
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { img, _ in
                    DispatchQueue.main.async {
                        if let img = img { completion(img, region) } else { legacyWindow(id, frame: frame, display: display, completion: completion) }
                    }
                }
            }
        } else {
            legacyWindow(id, frame: frame, display: display, completion: completion)
        }
    }

    /// macOS 11–13（或 ScreenCaptureKit 拿不到时）：CGWindowListCreateImage 截窗口框与屏的交集，只含这个窗口。
    private static func legacyWindow(_ id: CGWindowID, frame: CGRect, display: CGDirectDisplayID?, completion: @escaping (CGImage?, CGRect) -> Void) {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &n)
        let displays = ids.prefix(Int(n)).map { ($0, CGDisplayBounds($0)) }
        let pick = displays.first(where: { $0.0 == display }) ?? displays.max { a, b in
            let ia = a.1.intersection(frame), ib = b.1.intersection(frame)
            return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
        }
        guard let d = pick else { completion(nil, .null); return }
        let region = frame.intersection(d.1)
        guard !region.isNull, region.width >= 1, region.height >= 1 else { completion(nil, .null); return }
        // kCGWindowListOptionIncludingWindow = 8；BoundsIgnoreFraming(1) | BestResolution(8)
        completion(legacyImage(region, list: 8, window: id, options: 1 | 8), region)
    }

    /// 诊断（--diagnose-windows <输出文件>）：把屏幕上的普通窗口按「截取窗口」用的参数各抓一遍，
    /// 只记几何数字——CGWindowList 窗口框、SCWindow.frame、过滤器 contentRect 与倍率、出图尺寸、不透明区域——不存画面。
    /// 另抓两种对照：不设输出尺寸、保留阴影。要从访达或 open 启动（屏幕录制授权按应用算），跑完退出。
    @available(macOS 14.0, *)
    static func diagnoseWindows(to url: URL, done: @escaping () -> Void) {
        let wins = windowList().filter { !$0.isSystemBar && $0.layer == 0 && $0.frame.width > 200 && $0.frame.height > 150 }.prefix(12)
        var lines: [String] = []
        for sc in NSScreen.screens {
            let id = displayID(sc)
            lines.append(String(format: "屏幕 %u：NSScreen %@ 倍率 %.1f，CGDisplayBounds %@", id, NSStringFromRect(sc.frame), sc.backingScaleFactor, NSStringFromRect(CGDisplayBounds(id))))
        }
        let screens = NSScreen.screens
        let screenInfo = screens.map { (displayID($0), $0.frame) }
        captureScreens(screens, cursor: false) { frozenImages in
        DispatchQueue.global().async {
            func opaque(_ img: CGImage?, _ th: UInt8) -> String {
                guard let img = img, let f = FrozenImage.from(img, scale: 1) else { return "无" }
                var i = f.image
                var r = ls_rect()
                return ls_image_opaque_bounds(&i, th, &r) == 1 ? String(format: "(%.0f,%.0f %.0fx%.0f)", r.x, r.y, r.w, r.h) : "全透明"
            }
            func shot(_ filter: SCContentFilter, _ cfg: SCStreamConfiguration) -> CGImage? {
                let sem = DispatchSemaphore(value: 0)
                var out: CGImage?
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { img, err in
                    out = img
                    if let err = err { lines.append("    出错：\(err.localizedDescription)") }
                    sem.signal()
                }
                _ = sem.wait(timeout: .now() + 5)
                return out
            }
            let sem = DispatchSemaphore(value: 0)
            var content: SCShareableContent?
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, err in
                content = c
                if let err = err { lines.append("取窗口列表出错：\(err.localizedDescription)") }
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 5)
            for w in wins {
                lines.append("")
                lines.append(String(format: "窗口 %u %@ 层 %d：CGWindowList 框 %@", w.id, w.owner, w.layer, NSStringFromRect(w.frame)))
                guard let scw = content?.windows.first(where: { $0.windowID == w.id }) else { lines.append("    SCShareableContent 里没有这个窗口"); continue }
                let filter = SCContentFilter(desktopIndependentWindow: scw)
                let scale = CGFloat(filter.pointPixelScale)
                lines.append(String(format: "    SCWindow.frame %@，filter.contentRect %@，pointPixelScale %.2f", NSStringFromRect(scw.frame), NSStringFromRect(filter.contentRect), scale))
                let a = SCStreamConfiguration()
                a.width = Int(filter.contentRect.width * scale)
                a.height = Int(filter.contentRect.height * scale)
                a.showsCursor = false
                a.ignoreShadowsSingleWindow = true
                a.captureResolution = .best
                a.pixelFormat = kCVPixelFormatType_32BGRA
                lines.append("    截图参数：输出 \(a.width)x\(a.height)，scalesToFit \(a.scalesToFit)，preservesAspectRatio \(a.preservesAspectRatio)")
                let ia = shot(filter, a)
                lines.append("    [旧方式 desktopIndependentWindow] 出图 \(ia.map { "\($0.width)x\($0.height)" } ?? "无")，不透明(α≥250) \(opaque(ia, 250))，有内容(α≥1) \(opaque(ia, 1))")
                let b = SCStreamConfiguration()
                b.showsCursor = false
                b.ignoreShadowsSingleWindow = true
                b.captureResolution = .best
                b.pixelFormat = kCVPixelFormatType_32BGRA
                let ib = shot(filter, b)
                lines.append("    [不设输出尺寸] 默认输出 \(b.width)x\(b.height)，出图 \(ib.map { "\($0.width)x\($0.height)" } ?? "无")，不透明 \(opaque(ib, 250))")
                let c = SCStreamConfiguration()
                c.width = a.width
                c.height = a.height
                c.showsCursor = false
                c.ignoreShadowsSingleWindow = false
                c.captureResolution = .best
                c.pixelFormat = kCVPixelFormatType_32BGRA
                let ic = shot(filter, c)
                lines.append("    [保留阴影] 出图 \(ic.map { "\($0.width)x\($0.height)" } ?? "无")，不透明 \(opaque(ic, 250))，有内容 \(opaque(ic, 1))")
                // 旧方式（窗口画面铺满窗口框）与现用方式，各自和冻结画面在选区内比对
                guard let ia = ia, let (did, sframe) = screenInfo.first(where: { CGDisplayBounds($0.0).contains(CGPoint(x: w.frame.midX, y: w.frame.midY)) }),
                      let fcg = frozenImages[did] else { lines.append("    冻结画面：没有"); continue }
                let fscale = CGFloat(fcg.width) / sframe.width
                let db = CGDisplayBounds(did)
                let local = CGRect(x: w.frame.minX - db.minX, y: w.frame.minY - db.minY, width: w.frame.width, height: w.frame.height)
                let sel = local.intersection(CGRect(origin: .zero, size: sframe.size))
                let pw = Int((local.width * fscale).rounded()), ph = Int((local.height * fscale).rounded())
                guard let frozen = FrozenImage.from(fcg, scale: fscale),
                      let canvas = FrozenImage.make(width: pw, height: ph, scale: fscale, space: fcg.colorSpace, draw: { ctx in
                          // make 的 ctx 是左上原点；铺满 = 现在截图时的画法
                          Draw.image(ctx, ia, in: CGRect(x: 0, y: 0, width: pw, height: ph))
                      }) else { continue }
                let selF = CGRect(x: sel.minX * fscale, y: sel.minY * fscale, width: sel.width * fscale, height: sel.height * fscale)
                let selC = CGRect(x: (sel.minX - local.minX) * fscale, y: (sel.minY - local.minY) * fscale, width: sel.width * fscale, height: sel.height * fscale)
                var fi = frozen.image, ci = canvas.image
                let sim = ls_image_similarity(&fi, selF.ls, &ci, selC.ls, 48)
                lines.append(String(format: "    冻结画面 %dx%d（倍率 %.3f），窗口框换算 %dx%d，选区 %@：旧方式铺满后与冻结画面相似度 %.3f",
                                    fcg.width, fcg.height, fscale, pw, ph, NSStringFromRect(sel), sim))
                let sem2 = DispatchSemaphore(value: 0)
                var newImg: CGImage?
                var newRegion = CGRect.null
                DispatchQueue.main.async {
                    captureWindow(w.id, frame: w.frame, display: did) { img, region in newImg = img; newRegion = region; sem2.signal() }
                }
                _ = sem2.wait(timeout: .now() + 5)
                if let ni = newImg, let nf = FrozenImage.from(ni, scale: fscale) {
                    let r = newRegion.offsetBy(dx: -db.minX, dy: -db.minY)
                    let rf = CGRect(x: r.minX * fscale, y: r.minY * fscale, width: r.width * fscale, height: r.height * fscale)
                    var nimg = nf.image
                    let sim2 = ls_image_similarity(&fi, rf.ls, &nimg, CGRect(x: 0, y: 0, width: ni.width, height: ni.height).ls, 48)
                    lines.append(String(format: "    [现用] 覆盖 %@ 出图 %dx%d 不透明 %@，与冻结画面相似度 %.3f（被别的窗口挡住时会低，这是对的）",
                                        NSStringFromRect(newRegion), ni.width, ni.height, opaque(ni, 250), sim2))
                }
            }
            try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            DispatchQueue.main.async { done() }
        }
        }
    }


    static var hasPermission: Bool {
        if #available(macOS 10.15, *) { return CGPreflightScreenCaptureAccess() }
        return true
    }
}
