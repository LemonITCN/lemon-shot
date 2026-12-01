import AppKit

// 入口：--selftest 离屏渲染界面状态后退出；否则作为菜单栏应用运行。
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--selftest") {
    let dir = i + 1 < args.count ? args[i + 1] : "selftest"
    exit(SelfTest.run(outputDir: dir, args: args))
}

// 诊断窗口截图的几何（见 ScreenCapture.diagnoseWindows）：要用 open 启动才有屏幕录制授权
if let i = args.firstIndex(of: "--diagnose-windows"), i + 1 < args.count {
    let out = URL(fileURLWithPath: args[i + 1])
    _ = NSApplication.shared
    if #available(macOS 14.0, *) {
        ScreenCapture.diagnoseWindows(to: out) { exit(0) }
        RunLoop.main.run()
    }
    exit(1)
}

if let i = args.firstIndex(of: "--diagnose-offscreen"), i + 1 < args.count {
    let out = URL(fileURLWithPath: args[i + 1])
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    if #available(macOS 14.0, *) {
        DispatchQueue.main.async { CaptureDiagnostics.run(to: out) { exit(0) } }
        app.run()
    }
    exit(1)
}

// 截图层收起后是否全部释放（见 CaptureReleaseCheck）
if args.contains("--diagnose-capture-release") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Settings.shared.persistent = false
    Settings.shared.load()
    AppState.shared.persistent = false
    I18n.load()
    DispatchQueue.main.async {
        CaptureReleaseCheck.run(real: args.contains("--real"), pauseOnLeak: args.contains("--pause"), log: { print($0); fflush(stdout) }) { exit($0 ? 0 : 1) }
    }
    app.run()
}

// 自动更新端到端诊断（见 UpdateDiagnose、docs/testing.md）：无界面，检查 → 下载 → 核对 →（--apply）替换
if args.contains("--diagnose-update") {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    Settings.shared.persistent = false
    Settings.shared.load()
    AppState.shared.persistent = false
    I18n.load()
    DispatchQueue.main.async { UpdateDiagnose.run(args: args) { exit($0) } }
    RunLoop.main.run()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
