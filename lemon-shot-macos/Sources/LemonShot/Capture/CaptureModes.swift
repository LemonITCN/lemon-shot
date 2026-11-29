import AppKit
import LemonShotCore

/// 其他截图方式（spec 2.9）：光标下窗口、全屏、延时、多窗口合成。上次区域与预设尺寸走截图层（CaptureController.start 的 initial）。
enum CaptureModes {
    /// 截取光标下的窗口：不进截图层，按 capture.windowCorners/Shadow 加圆角阴影，然后按 enterAction 输出。
    static func captureWindowUnderCursor() {
        guard !CaptureController.shared.isActive, CaptureController.ensurePermission() else { return }
        guard let w = ScreenCapture.windowUnderCursor() else {
            captureFullscreen()
            return
        }
        // 截光标所在屏上的那部分窗口（窗口跨屏时只截这块屏上的）
        let display = ScreenCapture.screen(at: NSEvent.mouseLocation).map { ScreenCapture.displayID($0) }
        ScreenCapture.captureWindow(w.id, frame: w.frame, display: display) { img, region in
            guard let img = img else { return }
            let scale = max(1, CGFloat(img.width) / max(1, region.width))
            let s = Settings.shared
            let framed = frameWindow(img, scale: scale, corners: s.bool("capture.windowCorners"), shadow: s.bool("capture.windowShadow"))
            let primaryH = NSScreen.screens.first?.frame.height ?? 0
            let pinFrame = CGRect(x: region.minX, y: primaryH - region.maxY, width: region.width, height: region.height)
            let kind = Export.output(kindFor: s.string("save.enterAction")) ?? .copy
            Export.output(Export.standardize(Export.Result(image: framed, scale: scale)), kind, pinFrame: pinFrame)
        }
    }

    /// 截取光标所在屏的整屏。
    static func captureFullscreen() {
        guard !CaptureController.shared.isActive, CaptureController.ensurePermission() else { return }
        guard let screen = ScreenCapture.screen(at: NSEvent.mouseLocation) else { return }
        Toast.dismiss(animated: false)
        ScreenCapture.captureScreens([screen], cursor: Settings.shared.bool("capture.captureCursor")) { images in
            guard let img = images[ScreenCapture.displayID(screen)] else { return }
            let scale = CGFloat(img.width) / screen.frame.width
            let kind = Export.output(kindFor: Settings.shared.string("save.enterAction")) ?? .copy
            Export.output(Export.standardize(Export.Result(image: img, scale: scale)), kind, pinFrame: screen.frame)
        }
    }

    /// 窗口截图的圆角 + 阴影（capture.window*）。
    static func frameWindow(_ img: CGImage, scale: CGFloat, corners: Bool, shadow: Bool) -> CGImage {
        frame(img, scale: scale, prefix: "capture.window", corners: corners, shadow: shadow)
    }

    /// 拖出（或按 F、上次区域、预设尺寸得到）的区域截图：按 capture.regionCorners/Shadow 加圆角阴影，都关时原样返回。
    static func frameRegion(_ img: CGImage, scale: CGFloat) -> CGImage {
        let s = Settings.shared
        return frame(img, scale: scale, prefix: "capture.region", corners: s.bool("capture.regionCorners"), shadow: s.bool("capture.regionShadow"))
    }

    /// 圆角 + 阴影（像素单位交给 ls_image_frame）。prefix 下读 CornerRadius、ShadowRadius、ShadowColor（逻辑点乘缩放）。
    /// 阴影向下偏移取阴影半径的 1/3。
    static func frame(_ img: CGImage, scale: CGFloat, prefix: String, corners: Bool, shadow: Bool) -> CGImage {
        guard corners || shadow, let src = FrozenImage.from(img, scale: scale) else { return img }
        let s = Settings.shared
        let radius = corners ? Float(s.double(prefix + "CornerRadius") * Double(scale)) : 0
        let sr = shadow ? Float(s.double(prefix + "ShadowRadius") * Double(scale)) : 0
        guard radius > 0 || sr > 0 else { return img }
        var input = src.image
        var out = ls_image()
        let color = Theme.lsColor(hex: s.string(prefix + "ShadowColor"))
        guard ls_image_frame(&input, radius, sr, sr / 3, color, &out) == 0, let fz = FrozenImage.adopt(out, scale: scale, space: src.colorSpace) else { return img }
        return fz.cgImage
    }

    /// 截图层里单击选中的窗口（spec 2.9）：只截这个窗口在本屏上的部分（被别的窗口挡住的地方也完整、窗口外透明），叠上标注，
    /// 按 capture.windowCorners/Shadow 加圆角阴影。截不到时用冻结画面裁剪再加圆角阴影。
    /// 圆角阴影都关着、或是菜单栏、程序坞时返回 nil，照普通选区导出。
    /// 窗口画面与选区逐像素对应（ScreenCapture.captureWindow 返回的画面精确覆盖窗口框与屏的交集），标注按同样的坐标叠上去。
    /// 标注层和退回用的裁剪在这里画好：会话随截图层一起释放，返回的闭包在截图层关闭后运行。
    static func prepareWindowShot(session: Session, window: ScreenCapture.WindowInfo, display: CGDirectDisplayID) -> ((@escaping (Export.Result?) -> Void) -> Void)? {
        let s = Settings.shared
        let corners = s.bool("capture.windowCorners"), shadow = s.bool("capture.windowShadow")
        guard corners || shadow, !window.isSystemBar else { return nil }
        let scale = session.scale
        let displayBounds = CGDisplayBounds(display)
        // 画布 = 窗口框与本屏的交集（CG 全局坐标），即选区
        let region = window.frame.intersection(displayBounds)
        guard !region.isNull else { return nil }
        let local = region.offsetBy(dx: -displayBounds.minX, dy: -displayBounds.minY)
        let pw = Int((local.width * scale).rounded()), ph = Int((local.height * scale).rounded())
        guard pw > 0, ph > 0, let fallback = Export.render(session: session, applyResolution: false) else { return nil }
        let space = session.frozen.colorSpace
        // 标注层：画布大小的透明图，坐标与冻结画面一致，裁到选区内
        var overlay: CGImage?
        if session.shapeCount > 0, let ctx = Export.bitmapContext(width: pw, height: ph, space: space) {
            ctx.translateBy(x: 0, y: CGFloat(ph))
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -local.minX, y: -local.minY)
            ctx.clip(to: session.state.selection.cg)
            AnnotRender.drawAll(ctx, session: session)
            overlay = ctx.makeImage()
        }
        return { done in
            ScreenCapture.captureWindow(window.id, frame: window.frame, display: display) { img, got in
                var base = fallback.image
                if let img = img, !got.isNull, let ctx = Export.bitmapContext(width: pw, height: ph, space: space) {
                    // 窗口画面按它实际覆盖的区域放进画布（窗口没动过时就是整块画布）；位图左下原点
                    let r = CGRect(x: (got.minX - region.minX) * scale, y: (got.minY - region.minY) * scale, width: got.width * scale, height: got.height * scale)
                    ctx.draw(img, in: CGRect(x: r.minX, y: CGFloat(ph) - r.maxY, width: r.width, height: r.height))
                    if let o = overlay { ctx.draw(o, in: CGRect(x: 0, y: 0, width: pw, height: ph)) }
                    if let composed = ctx.makeImage() { base = composed }
                }
                let framed = frameWindow(base, scale: scale, corners: corners, shadow: shadow)
                done(Export.standardize(Export.Result(image: framed, scale: scale)))
            }
        }
    }

    /// 多窗口：各窗口单独截图（同单窗口方式）按原位置合成在外接矩形内，透明背景。
    static func composeWindows(_ wins: [ScreenCapture.WindowInfo], scale: CGFloat, completion: @escaping (Export.Result?) -> Void) {
        guard !wins.isEmpty else { completion(nil); return }
        var images: [Int: CGImage] = [:]
        var pending = wins.count
        var regions: [Int: CGRect] = [:]
        for (i, w) in wins.enumerated() {
            ScreenCapture.captureWindow(w.id, frame: w.frame) { img, region in
                if let img = img { images[i] = img; regions[i] = region }
                pending -= 1
                if pending == 0 { finishCompose(wins, images, regions, scale: scale, completion: completion) }
            }
        }
    }

    private static func finishCompose(_ wins: [ScreenCapture.WindowInfo], _ images: [Int: CGImage], _ regions: [Int: CGRect], scale: CGFloat, completion: (Export.Result?) -> Void) {
        let s = Settings.shared
        let corners = s.bool("capture.multiWindowCorners"), shadow = s.bool("capture.multiWindowShadow")
        var union = CGRect.null
        for w in wins { union = union.union(w.frame) }
        // 阴影边距：ls_image_frame 每边留 阴影半径 + 向下偏移（半径的 1/3），外扩同样多，底部阴影才不被切掉
        let margin = shadow ? (CGFloat(s.double("capture.windowShadowRadius")) * 4 / 3).rounded(.up) + 1 : 0
        let canvas = union.insetBy(dx: -margin, dy: -margin)
        let pw = Int((canvas.width * scale).rounded()), ph = Int((canvas.height * scale).rounded())
        guard pw > 0, ph > 0, let ctx = Export.bitmapContext(width: pw, height: ph, space: Theme.sRGB) else { completion(nil); return }
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: 1, y: -1)
        // 按 z 序从下往上画（列表是选择顺序，这里按全局窗口列表的上下关系排）
        let z = ScreenCapture.windowList().map { $0.id }
        let order = wins.indices.sorted { a, b in
            (z.firstIndex(of: wins[a].id) ?? 0) > (z.firstIndex(of: wins[b].id) ?? 0)
        }
        for i in order {
            guard let raw = images[i], let region = regions[i] else { continue }
            // 画面覆盖的是 region（窗口在某块屏上的部分），按它的位置与像素尺寸放
            let wscale = CGFloat(raw.width) / max(1, region.width)
            let framed = frameWindow(raw, scale: wscale, corners: corners, shadow: shadow)
            let k = scale / wscale
            let dx = CGFloat(framed.width - raw.width) / 2 * k, dy = CGFloat(framed.height - raw.height) / 2 * k
            let x = (region.minX - canvas.minX) * scale - dx
            let y = (region.minY - canvas.minY) * scale - dy
            Draw.image(ctx, framed, in: CGRect(x: x, y: y, width: CGFloat(framed.width) * k, height: CGFloat(framed.height) * k))
        }
        guard let img = ctx.makeImage() else { completion(nil); return }
        completion(Export.standardize(Export.Result(image: img, scale: scale)))
    }

    // MARK: 延时截图

    private static var countdownPanel: NSPanel?
    private static var countdownTimer: Timer?

    static func captureDelayed() {
        guard !CaptureController.shared.isActive, countdownPanel == nil else { return }
        var remaining = max(1, Settings.shared.int("capture.delaySeconds"))
        let size = Theme.f("recordBar.countdownSize")
        let w = CountdownWidget(number: remaining)
        w.frame = CGRect(x: 0, y: 0, width: size, height: size)
        let host = WidgetHost(frame: w.frame, root: w)
        let panel = NSPanel(contentRect: w.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = .none
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        let sf = (ScreenCapture.screen(at: NSEvent.mouseLocation) ?? NSScreen.main)?.frame ?? .zero
        panel.setFrameOrigin(CGPoint(x: sf.midX - size / 2, y: sf.midY - size / 2))
        panel.orderFrontRegardless()
        countdownPanel = panel
        let sound = Settings.shared.bool("capture.delaySound")
        if sound { NSSound(named: "Tink")?.play() }
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            remaining -= 1
            if remaining <= 0 {
                t.invalidate()
                countdownTimer = nil
                countdownPanel?.orderOut(nil)
                countdownPanel?.close()
                countdownPanel = nil
                // 等倒计时窗口真正离开屏幕再冻结画面
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { CaptureController.shared.start() }
                return
            }
            w.number = remaining
            host.needsDisplay = true
            if sound { NSSound(named: "Tink")?.play() }
        }
    }
}

/// 延时截图倒计时：countdownSize 圆形 tipBg 底 + 大号数字。
final class CountdownWidget: Widget {
    var number: Int
    init(number: Int) { self.number = number }
    override func draw(_ ctx: CGContext) {
        Draw.ellipse(ctx, frame, fill: Theme.cap("tipBg"))
        Draw.text(ctx, String(number), font: Fonts.digits(frame.height * 0.46, .semibold), color: Theme.cap("tipText"), in: frame, align: .center, truncate: false)
    }
}
