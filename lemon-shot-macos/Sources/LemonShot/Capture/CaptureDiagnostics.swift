import AppKit
@_weakLinked import ScreenCaptureKit
import LemonShotCore

/// 诊断窗口部分在屏幕外、跨屏时，系统抓窗口（desktopIndependentWindow）返回的画面与窗口框的对应关系：
/// 自己建一个画着已知色块的无边框窗口，放在所有窗口最下层，分别摆在屏内、伸出屏幕边缘、跨两块屏，
/// 按「截取窗口」的参数抓，量色块在返回画面里的位置，算出实际的缩放与偏移。
/// 命令行：open -n LemonShot.app --args --diagnose-offscreen <输出文件>（屏幕录制授权按应用算，要用 open 启动）。
@available(macOS 14.0, *)
enum CaptureDiagnostics {
    /// 色块（窗口内的逻辑点，左上原点）与颜色
    static let markers: [(CGPoint, (CGFloat, CGFloat, CGFloat), String)] = [
        (CGPoint(x: 60, y: 60), (1, 0, 0), "红(左上)"),
        (CGPoint(x: 740, y: 60), (0, 0, 1), "蓝(右上)"),
        (CGPoint(x: 60, y: 440), (0, 0.8, 0), "绿(左下)"),
        (CGPoint(x: 740, y: 440), (1, 0, 1), "品红(右下)"),
        (CGPoint(x: 400, y: 250), (0, 0.8, 0.8), "青(中)"),
    ]
    static let size = CGSize(width: 800, height: 500)

    final class PatternView: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            bounds.fill()
            for (p, c, _) in CaptureDiagnostics.markers {
                NSColor(red: c.0, green: c.1, blue: c.2, alpha: 1).setFill()
                CGRect(x: p.x - 20, y: p.y - 20, width: 40, height: 40).fill()
            }
        }
    }

    static func run(to url: URL, done: @escaping () -> Void) {
        var lines: [String] = []
        for sc in NSScreen.screens {
            lines.append(String(format: "屏幕 %u：NSScreen %@ 倍率 %.1f", ScreenCapture.displayID(sc), NSStringFromRect(sc.frame), sc.backingScaleFactor))
        }
        let main = NSScreen.screens[0].frame
        let w = size.width, h = size.height
        // 摆放位置（Cocoa 坐标，窗口左下角）
        var cases: [(String, CGPoint)] = [
            ("全在主屏内（对照）", CGPoint(x: 100, y: 200)),
            ("伸出主屏右边 120pt", CGPoint(x: main.maxX - w + 120, y: 200)),
            ("伸出主屏下边 100pt", CGPoint(x: 100, y: main.minY - 100)),
            ("伸出主屏左边 150pt", CGPoint(x: main.minX - 150, y: 200)),
        ]
        if NSScreen.screens.count > 1 {
            // 跨主屏与上方那块屏的边界：一半在主屏，一半在上方
            cases.append(("跨主屏上边（一半在另一块屏）", CGPoint(x: 100, y: main.maxY - h / 2)))
        }
        // 子窗口：贴在主窗口顶上、向右伸出主窗口 150pt（像 Chromium 的工具栏条窗口）
        cases.append(("挂子窗口（顶部条，伸出右边 150pt）", CGPoint(x: 100, y: 200)))
        let child = NSWindow(contentRect: CGRect(x: 100, y: 200 + h - 60, width: w + 150, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
        child.isReleasedWhenClosed = false
        child.backgroundColor = NSColor(white: 0.85, alpha: 1)
        child.hasShadow = false
        let win = NSWindow(contentRect: CGRect(x: 100, y: 200, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = PatternView(frame: CGRect(origin: .zero, size: size))
        win.backgroundColor = .white
        win.hasShadow = false
        func step(_ i: Int) {
            guard i < cases.count else {
                win.removeChildWindow(child)
                child.orderOut(nil)
                win.orderOut(nil)
                try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
                done()
                return
            }
            let (name, origin) = cases[i]
            win.setFrameOrigin(origin)
            win.orderBack(nil)
            if name.hasPrefix("挂子窗口") {
                child.setFrameOrigin(CGPoint(x: origin.x, y: origin.y + h - 60))
                win.addChildWindow(child, ordered: .above)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let num = CGWindowID(win.windowNumber)
                let cgFrame = CGRect(x: origin.x, y: main.maxY - origin.y - h, width: w, height: h)
                SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
                    guard let scw = content?.windows.first(where: { $0.windowID == num }) else {
                        DispatchQueue.main.async { lines.append("\n\(name)：SCShareableContent 里没有测试窗口"); step(i + 1) }
                        return
                    }
                    let filter = SCContentFilter(desktopIndependentWindow: scw)
                    let scale = CGFloat(filter.pointPixelScale)
                    let cfg = SCStreamConfiguration()
                    cfg.width = Int(filter.contentRect.width * scale)
                    cfg.height = Int(filter.contentRect.height * scale)
                    cfg.showsCursor = false
                    cfg.ignoreShadowsSingleWindow = true
                    cfg.captureResolution = .best
                    cfg.pixelFormat = kCVPixelFormatType_32BGRA
                    SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { img, err in
                        DispatchQueue.main.async {
                            lines.append("")
                            lines.append("\(name)：窗口框(CG) \(NSStringFromRect(cgFrame))，SCWindow.frame \(NSStringFromRect(scw.frame))，contentRect \(NSStringFromRect(filter.contentRect))，pointPixelScale \(scale)，输出 \(cfg.width)x\(cfg.height)")
                            if let err = err { lines.append("    出错：\(err.localizedDescription)") }
                            lines.append("  [旧方式 desktopIndependentWindow]")
                            if let img = img { lines.append(analyze(img, scale: scale, offset: .zero)) }
                            // 现在用的方式：屏幕上只画这个窗口，按窗口框与屏的交集截
                            ScreenCapture.captureWindow(num, frame: cgFrame) { img2, region in
                                lines.append("  [现用 ScreenCapture.captureWindow] 覆盖区域 \(NSStringFromRect(region))")
                                if let img2 = img2 {
                                    // 色块期望位置 = (窗口内位置 + 窗口左上 - 区域左上) × 倍率
                                    lines.append(analyze(img2, scale: scale, offset: CGPoint(x: cgFrame.minX - region.minX, y: cgFrame.minY - region.minY)))
                                } else {
                                    lines.append("    没截到")
                                }
                                step(i + 1)
                            }
                        }
                    }
                }
            }
        }
        step(0)
    }

    /// 量每个色块在返回画面里的中心，与「窗口内位置 × 倍率」比较，再用左上、右下两块算出整体缩放与偏移
    static func analyze(_ img: CGImage, scale: CGFloat, offset: CGPoint) -> String {
        guard let f = FrozenImage.from(img, scale: 1) else { return "    读不了画面" }
        let im = f.image
        var out = ["    出图 \(img.width)x\(img.height)"]
        var bb = ls_rect()
        var mi = im
        if ls_image_opaque_bounds(&mi, 250, &bb) == 1 { out.append(String(format: "    不透明区域 (%.0f,%.0f %.0fx%.0f)", bb.x, bb.y, bb.w, bb.h)) }
        var found: [String: CGPoint] = [:]
        for (p, c, name) in markers {
            var sx = 0.0, sy = 0.0, n = 0.0
            for y in 0..<Int(im.height) {
                let row = im.data! + y * Int(im.stride)
                for x in 0..<Int(im.width) {
                    let b = Double(row[x * 4]), g = Double(row[x * 4 + 1]), r = Double(row[x * 4 + 2]), a = Double(row[x * 4 + 3])
                    guard a > 200 else { continue }
                    if abs(r / 255 - Double(c.0)) < 0.25 && abs(g / 255 - Double(c.1)) < 0.25 && abs(b / 255 - Double(c.2)) < 0.25 { sx += Double(x); sy += Double(y); n += 1 }
                }
            }
            let ex = (p.x + offset.x) * scale, ey = (p.y + offset.y) * scale
            if n > 0 {
                let q = CGPoint(x: sx / n + 0.5, y: sy / n + 0.5)
                found[name] = q
                out.append(String(format: "    %@ 期望 (%.0f,%.0f) 实际 (%.1f,%.1f) 面积 %.0f", name, ex, ey, q.x, q.y, n))
            } else {
                out.append(String(format: "    %@ 期望 (%.0f,%.0f) 没找到（可能在屏外）", name, ex, ey))
            }
        }
        if let a = found["红(左上)"], let b = found["品红(右下)"] {
            let kx = (b.x - a.x) / ((740 - 60) * scale), ky = (b.y - a.y) / ((440 - 60) * scale)
            out.append(String(format: "    推算：横向缩放 %.4f，纵向缩放 %.4f，窗口左上对应画面 (%.1f,%.1f)，应为 (%.1f,%.1f)", kx, ky,
                              a.x - 60 * scale * kx, a.y - 60 * scale * ky, offset.x * scale, offset.y * scale))
        }
        return out.joined(separator: "\n")
    }
}
