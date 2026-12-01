import AppKit

/// 自动更新提示卡片（docs/update.md 5.1）：主屏右上角（菜单栏下方）距屏幕边 16pt，宽 340pt，高随内容。
/// 左侧 40pt 应用图标；右侧标题 + 最多 3 行更新说明；最下面一行按钮右对齐：「更新内容」链接、「稍后」、主按钮。
final class UpdateCardWidget: Widget {
    enum Kind { case ready, available }

    let kind: Kind
    let version: String
    let notes: [String]
    let whatsNew = LinkW(L("update.whatsNew"))
    let later = ButtonW(L("update.later"))
    let primary: ButtonW

    static let width: CGFloat = 340
    static let pad: CGFloat = 16
    static let iconSize: CGFloat = 40
    static let iconGap: CGFloat = 12
    static let titleHeight: CGFloat = 20
    static let noteHeight: CGFloat = 16
    static let maxNotes = 3

    init(kind: Kind, version: String, notes: [String]) {
        self.kind = kind
        self.version = version
        self.notes = notes
        primary = ButtonW(L(kind == .ready ? "update.restart" : "update.download"), kind: .primary)
        super.init()
        add(whatsNew)
        add(later)
        add(primary)
    }

    override var isInteractive: Bool { true }

    var title: String { L(kind == .ready ? "update.readyTitle" : "update.availableTitle", ["version": version]) }
    private var shownNotes: Int { min(notes.count, UpdateCardWidget.maxNotes) }

    static func size(notes: Int) -> CGSize {
        let n = CGFloat(min(notes, maxNotes))
        var h = pad + titleHeight
        if n > 0 { h += 4 + n * noteHeight }
        h += 12 + Theme.f("window.controlHeight") + pad
        return CGSize(width: width, height: ceil(max(h, pad * 2 + iconSize)))
    }

    var textX: CGFloat { frame.minX + UpdateCardWidget.pad + UpdateCardWidget.iconSize + UpdateCardWidget.iconGap }

    override func layout() {
        let ch = Theme.f("window.controlHeight")
        let y = frame.maxY - UpdateCardWidget.pad - ch
        var x = frame.maxX - UpdateCardWidget.pad
        for b in [primary, later] {
            let s = b.preferredSize()
            x -= s.width
            b.frame = CGRect(x: x, y: y, width: s.width, height: ch)
            x -= 8
        }
        let ls = whatsNew.preferredSize()
        x -= 4
        whatsNew.frame = CGRect(x: x - ls.width, y: y, width: ls.width, height: ch)
    }

    override func draw(_ ctx: CGContext) {
        let r = frame
        Draw.panel(ctx, r, radius: Theme.f("popover.radius"), fill: Theme.color("popoverBg"), border: Theme.color("border"),
                   shadow: Theme.color("shadow"), blur: Theme.f("toolbar.shadowBlur"), offsetY: Theme.f("toolbar.shadowOffsetY"))
        let p = UpdateCardWidget.pad
        AppIcon.draw(ctx, CGRect(x: r.minX + p, y: r.minY + p, width: UpdateCardWidget.iconSize, height: UpdateCardWidget.iconSize))
        let tx = textX
        let tw = r.maxX - p - tx
        Draw.text(ctx, title, font: Fonts.semibold(Fonts.title), color: Theme.color("text"),
                  in: CGRect(x: tx, y: r.minY + p, width: tw, height: UpdateCardWidget.titleHeight))
        var y = r.minY + p + UpdateCardWidget.titleHeight + 4
        let font = Fonts.ui(Fonts.caption)
        let color = Theme.color("textSecondary")
        for i in 0..<shownNotes {
            var line = notes[i]
            // 多于 3 行时第 3 行末尾截断（放得下也加 …）
            let last = i == UpdateCardWidget.maxNotes - 1 && notes.count > UpdateCardWidget.maxNotes
            if last {
                let ell = Draw.textWidth("…", font)
                while !line.isEmpty && Draw.textWidth(line, font) + ell > tw { line.removeLast() }
                line += "…"
            }
            Draw.text(ctx, line, font: font, color: color, in: CGRect(x: tx, y: y, width: tw, height: UpdateCardWidget.noteHeight))
            y += UpdateCardWidget.noteHeight
        }
        drawChildren(ctx)
    }
}

/// 文字链接样式的按钮（accent 色文字，悬停加下划线，手形光标）。
final class LinkW: Control {
    var title: String
    var action: (() -> Void)?

    init(_ title: String, action: (() -> Void)? = nil) {
        self.title = title
        self.action = action
        super.init()
        hoverCursor = .pointingHand
    }

    var font: NSFont { Fonts.ui(Fonts.body) }

    override func preferredSize() -> CGSize {
        CGSize(width: Draw.textWidth(title, font) + 4, height: controlHeight)
    }

    override func draw(_ ctx: CGContext) {
        let color = Theme.color(pressed ? "accentHover" : "accent")
        let w = Draw.text(ctx, title, font: font, color: color, in: frame.insetBy(dx: 2, dy: 0), truncate: false)
        if hovered {
            let base = frame.midY + (font.ascender + font.descender) / 2 + 2
            Draw.fill(ctx, CGRect(x: frame.minX + 2, y: base, width: w, height: 1), color)
        }
    }

    override func mouseUp(_ p: CGPoint, inside: Bool, event: NSEvent?) { if inside { action?() } }
}

/// 卡片窗口：不抢焦点、置顶、不进截图/录屏画面、所有桌面可见；四周留画阴影的透明边，透明边不接鼠标。
private final class UpdateCardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 卡片的显示与隐藏：ready / available 时显示；「稍后」后本次运行不再弹这个版本；截图层、录屏、长截图期间藏起来，结束后再显示。
final class UpdateCardController {
    static let shared = UpdateCardController()
    /// 已经建过（更新器有过状态变化）；没建过时截图不用管它，也不在截图流程里顺手创建
    private(set) static var exists = false
    private init() { UpdateCardController.exists = true }
    static let margin = ChromeHost.margin
    static let screenGap: CGFloat = 16

    private var panel: UpdateCardPanel?
    private var host: WidgetHost?
    private var widget: UpdateCardWidget?
    private var wanted: (UpdateCardWidget.Kind, Updater.Info)?
    /// 本次运行点过「稍后」的版本。
    private var dismissed = Set<String>()
    private var pollTimer: Timer?
    private var monitors: [Any] = []
    private var observing = false

    func stateChanged(_ s: Updater.State) {
        observe()
        switch s {
        case .ready(let i): wanted = (.ready, i)
        case .available(let i, _): wanted = (.available, i)
        // 「发现新版本」时定时检查：结果出来前卡片留着，不闪一下
        case .checking: break
        default: wanted = nil
        }
        refresh()
    }

    /// 手动检查时版本没变：本次「稍后」过的也再弹一次。
    func showAgain() {
        if let w = wanted { dismissed.remove(w.1.version) }
        refresh()
    }

    /// 截图层出现前立即藏起来（冻结画面里不能有它），结束后由定时检查再显示。
    static func hideForCapture() {
        guard exists else { return }
        shared.hidePanel()
        shared.refresh()
    }

    /// 截图层、录屏（含停止后写文件）、长截图期间不显示。
    static var suppressed: Bool {
        CaptureController.shared.isActive || RecordFeature.hasSession || LongShotSession.current != nil
    }

    private func observe() {
        guard !observing else { return }
        observing = true
        let rebuild: (Notification) -> Void = { [weak self] _ in
            guard let self = self, self.panel != nil else { return }
            self.hidePanel()
            self.refresh()
        }
        NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: .main, using: rebuild)
        NotificationCenter.default.addObserver(forName: I18n.didChange, object: nil, queue: .main, using: rebuild)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: rebuild)
    }

    private func refresh() {
        guard let want = wanted, !dismissed.contains(want.1.version) else {
            stopPolling()
            hidePanel()
            return
        }
        let (kind, info) = want
        // 有想显示的卡片就每秒看一次：截图层、录屏结束后再显示
        startPolling()
        if UpdateCardController.suppressed {
            hidePanel()
            return
        }
        if let w = widget, w.kind == kind, w.version == info.version, w.notes == info.notes, panel != nil { return }
        hidePanel()
        showPanel(kind, info)
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    static func makeWidget(_ kind: UpdateCardWidget.Kind, version: String, notes: [String], origin: CGPoint) -> UpdateCardWidget {
        let w = UpdateCardWidget(kind: kind, version: version, notes: notes)
        w.frame = CGRect(origin: origin, size: UpdateCardWidget.size(notes: notes.count))
        w.layout()
        return w
    }

    private func showPanel(_ kind: UpdateCardWidget.Kind, _ info: Updater.Info) {
        let m = UpdateCardController.margin
        let w = UpdateCardController.makeWidget(kind, version: info.version, notes: info.notes, origin: CGPoint(x: m, y: m))
        let size = w.frame.size
        w.whatsNew.action = { NSWorkspace.shared.open(Updater.changelogURL) }
        w.later.action = { [weak self] in
            self?.dismissed.insert(info.version)
            self?.refresh()
        }
        w.primary.action = {
            if kind == .ready { Updater.shared.applyFromUI() } else { NSWorkspace.shared.open(Updater.websiteURL) }
        }
        let full = CGRect(x: 0, y: 0, width: size.width + 2 * m, height: size.height + 2 * m)
        let h = WidgetHost(frame: full, root: w)
        h.passThroughMargin = true
        // 主屏（菜单栏所在的屏）右上角，菜单栏下方
        let screen = NSScreen.screens.first ?? NSScreen.main
        let vis = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let g = UpdateCardController.screenGap
        let origin = CGPoint(x: (vis.maxX - g - size.width - m).rounded(), y: (vis.maxY - g - size.height - m).rounded())
        let p = UpdateCardPanel(contentRect: CGRect(origin: origin, size: full.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        p.sharingType = .none
        p.appearance = Theme.appearance
        p.contentView = h
        panel = p
        host = h
        widget = w
        updateMousePassThrough()
        installMonitors()
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { c in
            c.duration = Theme.f("animation.normalMs") / 1000
            p.animator().alphaValue = 1
        }
    }

    private func hidePanel() {
        removeMonitors()
        host?.hideTooltip()
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        host = nil
        widget = nil
    }

    /// 透明阴影边不接鼠标：鼠标不在卡片本身上时整个窗口忽略鼠标，点击落到下面的窗口。
    private func updateMousePassThrough() {
        guard let p = panel, let h = host else { return }
        let body = p.convertToScreen(h.convert(h.root.frame, to: nil))
        let inside = body.contains(NSEvent.mouseLocation)
        if p.ignoresMouseEvents == inside { p.ignoresMouseEvents = !inside }
    }

    private func installMonitors() {
        removeMonitors()
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in self?.updateMousePassThrough() }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.updateMousePassThrough(); return e }) { monitors.append(l) }
    }

    private func removeMonitors() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
    }

    // MARK: 自测

    /// 卡片 + 四周阴影边，垫在假屏幕右上角上。
    static func render(kind: UpdateCardWidget.Kind, version: String, notes: [String], background: CGImage?, scale: CGFloat) -> CGImage? {
        let m = margin
        let w = makeWidget(kind, version: version, notes: notes, origin: CGPoint(x: m, y: m))
        let size = CGSize(width: w.frame.width + 2 * m, height: w.frame.height + 2 * m)
        return Offscreen.render(size: size, scale: scale) { ctx in
            if let bg = background { Draw.image(ctx, bg, in: CGRect(origin: .zero, size: size)) }
            w.draw(ctx)
        }
    }
}
