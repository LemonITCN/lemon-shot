import AppKit
import LemonShotCore

/// 截图层收起后，整套截图层（每屏的窗口、视图、会话、冻结画面）必须全部释放，后台不留任何一屏大小的内存。
///
/// 在真正的 NSApp.run 事件循环里跑：鼠标、键盘事件用 postEvent 排进队列，由 AppKit 分发，与用户真实操作走同一条路
/// （分发途中抛出的 Objective-C 异常由 AppKit 接住、程序照常运行，但沿途 Swift 代码里的释放被跳过，
/// 截图层就留在内存里——macOS 27.2 的 +[NSCursor _moveCursor] 就是这样让每次截图漏掉一整屏）。
/// 每种用法：建截图层 → 按步骤操作 → 收起 → 检查对象是否都已释放。
///
/// 命令行：LemonShot --diagnose-capture-release [--real] [--pause]（GitHub 实测 macOS 每次都跑）
///   默认用假画面建截图层，窗口全透明、不激活本应用，不需要任何权限、不打扰正在用电脑的人、不碰剪贴板；
///   --real 走真实截屏流程（要屏幕录制授权，用 open 启动同证书签名的构建；屏幕会像截图时一样定格几次），多出单击窗口的用法；
///   --pause 有没释放的就停住 600 秒并打印进程号，用 leaks/heap 查是谁拿着（构建要带 get-task-allow）。
enum CaptureReleaseCheck {
    private final class Probe {
        weak var obj: AnyObject?
        let name: String
        init(_ o: AnyObject, _ n: String) { obj = o; name = n }
    }

    /// 一步操作：等 delay 秒后对当前截图层做 act。
    private struct Step {
        var delay: TimeInterval
        var act: (CaptureView) -> Void
    }

    /// 每屏一张纯灰画面，尺寸与真实截屏一致。
    private static func fakeImages() -> [CGDirectDisplayID: CGImage] {
        var out: [CGDirectDisplayID: CGImage] = [:]
        for s in NSScreen.screens {
            let w = Int(s.frame.width * s.backingScaleFactor), h = Int(s.frame.height * s.backingScaleFactor)
            let bi = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: Theme.sRGB, bitmapInfo: bi) else { continue }
            ctx.setFillColor(CGColor(gray: 0.6, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            if let img = ctx.makeImage() { out[ScreenCapture.displayID(s)] = img }
        }
        return out
    }

    // MARK: 排进事件队列的输入

    private static func mouse(_ v: CaptureView, _ type: NSEvent.EventType, _ p: CGPoint) {
        guard let w = v.window else { return }
        if let e = NSEvent.mouseEvent(with: type, location: v.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
            NSApp.postEvent(e, atStart: false)
        }
    }

    private static func drag(_ v: CaptureView, _ a: CGPoint, _ b: CGPoint) {
        mouse(v, .mouseMoved, a)
        mouse(v, .leftMouseDown, a)
        for i in 1...6 {
            let t = CGFloat(i) / 6
            mouse(v, .leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        mouse(v, .leftMouseUp, b)
    }

    private static func click(_ v: CaptureView, _ p: CGPoint) {
        mouse(v, .mouseMoved, p)
        mouse(v, .leftMouseDown, p)
        mouse(v, .leftMouseUp, p)
    }

    private static func key(_ v: CaptureView, _ code: UInt16, _ chars: String, _ mods: NSEvent.ModifierFlags = []) {
        guard let w = v.window else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                        context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }

    private static func esc(_ v: CaptureView) { key(v, 53, "\u{1b}") }
    private static func copy(_ v: CaptureView) { key(v, 8, "c", .command) }
    private static func tool(_ v: CaptureView, _ t: ls_tool) { v.sync(v.session.setTool(Int32(t.rawValue))) }

    // MARK: 用法

    private static let sel0 = CGPoint(x: 200, y: 150), sel1 = CGPoint(x: 600, y: 450)

    private static func scenarios(real: Bool) -> [(String, [Step])] {
        let select = Step(delay: 0.2) { drag($0, sel0, sel1) }
        var list: [(String, [Step])] = [
            ("打开后按 Esc", [Step(delay: 0.2) { esc($0) }]),
            // 鼠标在选区里显示「移动」光标、在边上和角上显示拉伸光标
            ("框选、鼠标移进选区和边角后按 Esc", [select, Step(delay: 0.2) {
                mouse($0, .mouseMoved, CGPoint(x: 400, y: 300))
                mouse($0, .mouseMoved, CGPoint(x: 400, y: 150))
                mouse($0, .mouseMoved, CGPoint(x: 200, y: 300))
                mouse($0, .mouseMoved, sel0)
                mouse($0, .mouseMoved, CGPoint(x: 600, y: 150))
            }, Step(delay: 0.2) { esc($0) }]),
            ("框选、拖动选区、拉伸右下角后复制", [select,
                Step(delay: 0.2) { drag($0, CGPoint(x: 400, y: 300), CGPoint(x: 450, y: 320)) },
                Step(delay: 0.2) { drag($0, CGPoint(x: 650, y: 470), CGPoint(x: 700, y: 520)) },
                Step(delay: 0.2) { copy($0) }]),
            ("框选、画矩形后复制", [select, Step(delay: 0.2) { v in
                tool(v, LS_TOOL_RECT)
                drag(v, CGPoint(x: 260, y: 200), CGPoint(x: 400, y: 300))
            }, Step(delay: 0.2) { copy($0) }]),
            ("框选、开始输入文字后按 Esc", [select, Step(delay: 0.2) { v in
                tool(v, LS_TOOL_TEXT)
                click(v, CGPoint(x: 300, y: 250))
            }, Step(delay: 0.3) { esc($0) }, Step(delay: 0.2) { esc($0) }]),
        ]
        if real {
            // 真实窗口列表：单击一个够大的窗口选中它
            func clickWindow(_ v: CaptureView) {
                let wins = CaptureController.shared.screens.first { $0.view === v }?.windows ?? []
                guard let w = wins.first(where: { $0.rect.w > 300 && $0.rect.h > 200 }) else { return }
                click(v, CGPoint(x: CGFloat(w.rect.x + w.rect.w / 2), y: CGFloat(w.rect.y + w.rect.h / 2)))
            }
            list += [
                ("单击窗口后复制", [Step(delay: 0.3) { clickWindow($0) }, Step(delay: 0.3) { copy($0) }]),
                ("单击窗口、画矩形后复制", [Step(delay: 0.3) { clickWindow($0) }, Step(delay: 0.3) { v in
                    tool(v, LS_TOOL_RECT)
                    let r = v.session.state.selection.cg
                    drag(v, CGPoint(x: r.minX + 40, y: r.minY + 40), CGPoint(x: r.minX + 200, y: r.minY + 140))
                }, Step(delay: 0.3) { copy($0) }]),
            ]
        }
        return list
    }

    // MARK: 运行

    /// 依次跑完全部用法后回调（true = 全部释放）。必须在 NSApp.run 里调用。
    static func run(real: Bool, pauseOnLeak: Bool, log: @escaping (String) -> Void, done: @escaping (Bool) -> Void) {
        Export.dryRun = true
        let list = scenarios(real: real)
        var failed = 0
        func next(_ i: Int) {
            guard i < list.count else {
                Export.dryRun = false
                log(failed == 0 ? "截图层释放检查通过（\(list.count) 种用法）" : "截图层释放检查失败 \(failed) 项")
                done(failed == 0)
                return
            }
            let (name, steps) = list[i]
            runOne(steps, real: real) { problem, probes in
                guard let p = problem else {
                    log("\(name)：全部释放")
                    next(i + 1)
                    return
                }
                failed += 1
                log("\(name)：\(p)")
                guard pauseOnLeak else { next(i + 1); return }
                for pr in probes where pr.obj != nil { log(String(format: "  %@ %p", pr.name, unsafeBitCast(pr.obj!, to: Int.self))) }
                log("进程 \(ProcessInfo.processInfo.processIdentifier) 停住 600 秒，用 leaks 查引用")
                DispatchQueue.main.asyncAfter(deadline: .now() + 600) { next(i + 1) }
            }
        }
        next(0)
    }

    private static func runOne(_ steps: [Step], real: Bool, done: @escaping (String?, [Probe]) -> Void) {
        let c = CaptureController.shared
        if real { c.start(.normal) } else { c.startForCheck(images: fakeImages()) }
        let deadline = Date(timeIntervalSinceNow: 5)
        func waitBuilt() {
            if c.screens.isEmpty {
                guard Date() < deadline else { done("截图层没建起来", []); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { waitBuilt() }
                return
            }
            var probes: [Probe] = []
            for (i, e) in c.screens.enumerated() {
                probes += [Probe(e.panel, "屏\(i) 窗口"), Probe(e.view, "屏\(i) 视图"), Probe(e.view.session, "屏\(i) 会话"), Probe(e.frozen, "屏\(i) 冻结画面")]
            }
            // 操作光标所在的那块屏（真实流程里就是用户操作的那块）；假画面时用第一块
            let m = NSEvent.mouseLocation
            weak var view = (real ? c.screens.first { NSMouseInRect(m, $0.screen.frame, false) } : nil)?.view ?? c.screens[0].view
            func step(_ k: Int) {
                guard k < steps.count else {
                    // 等异步收尾（关窗口、输出、切回原应用）做完再查。真泄漏永远不会释放；构建机慢时第一次收尾可能超过
                    // 0.8 秒，所以没释放的再每 0.2 秒看一次，最多再等 4 秒才判泄漏
                    DispatchQueue.main.asyncAfter(deadline: .now() + (real ? 2 : 0.8)) {
                        if c.isActive {
                            c.cancel()
                            done("操作完截图层没收起", probes)
                            return
                        }
                        let until = Date(timeIntervalSinceNow: 4)
                        func check() {
                            let alive = probes.filter { $0.obj != nil }.map { $0.name }
                            if !alive.isEmpty && Date() < until {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { check() }
                                return
                            }
                            done(alive.isEmpty ? nil : "收起后没释放 " + alive.joined(separator: "、"), probes)
                        }
                        check()
                    }
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + steps[k].delay) {
                    if let v = view, v.window != nil { steps[k].act(v) }
                    step(k + 1)
                }
            }
            step(0)
        }
        waitBuilt()
    }
}
