# 真机测试清单

自动构建（GitHub Actions）已经覆盖：两端编译、Windows 导入表（Win7 兼容）、内核单元测试、各系统上启动并离屏渲染全部界面。下面是只能在真机上由人操作验证的部分。每项写明怎么做、看什么。

## 通用（两端都测）

| 项目 | 怎么做 | 看什么 |
|---|---|---|
| 截图快捷键 | 按 Option+A / Alt+A | 0.1 秒内出截图层；光标所在屏拿到键盘焦点 |
| 多屏 | 两块不同缩放比的屏，分别框选、跨屏移动光标 | 选区只在一块屏；放大镜、工具栏位置正确；负坐标的屏也正常 |
| 4K/5K 拖动 | 大屏上拖选区、拖标注 | 跟手，不掉帧 |
| 标注 | 10 种工具各画一遍，改样式，撤销重做，滚轮调粗细与不透明度 | 与自测图一致 |
| 文字标注 | 中文输入法打字、换行、Esc、点别处 | 候选框位置正确；输入框与最终效果对齐 |
| 复制 | 复制后粘贴到微信、Office、画图/预览 | 都能粘贴，透明区域正常 |
| 保存 | png/jpg/webp/tiff/bmp/pdf（Mac 另有 heic） | 文件能被其他软件打开，颜色正常 |
| 贴图 | 贴图、缩放、透明度、拖到另一块屏、标注、贴图库 | 跨 DPI 屏尺寸正确；所有桌面显示 |
| 取色 | 放大镜里按 R/H/C | 复制的值与色彩空间设置一致 |
| 快捷键冲突 | 让微信占用 Alt+A 后启动 | 提示被占用、偏好设置里标红 |
| 文字识别 | 截中英文混排、代码、二维码 | 识别结果、合并换行、英文标点、连续识别、固定区域 |
| 翻译 | 微软免密钥；填密钥后试百度/腾讯/有道/DeepL/大模型 | 能出译文；缺密钥提示；断网提示 |
| 长截图 | 浏览器、资源管理器/访达、Word 里自动滚动和手动滚动 | 能接上、到底自动完成、结果图无重复或断层 |
| 带壳截图 | 内置屏、外接屏各截一次 | 自动匹配机型正确，外壳观感 |
| 录屏 | 区域/窗口/全屏，开麦克风与系统声音，暂停继续，画笔，点击与按键显示，摄像头 | 控制条与边框不进画面；画笔/点击/按键/摄像头进画面；音画同步；暂停接缝 |
| GIF | 录 10 秒 GIF | 进度提示、文件大小、播放流畅 |
| 录音 | 麦克风、系统声音、两者 | 电平条、文件格式 |
| 退出 | 录制中、识别中退出程序 | 文件写完整，不崩溃 |

## macOS 专项

- 权限：首次截图触发「屏幕录制」授权；授权后不重启也能用（或按提示重启）。辅助功能（长截图自动滚动）、输入监控（录屏按键显示）、麦克风、摄像头被拒后的提示与「去授权」跳转。
- macOS 15 起每月一次的「继续允许录屏」确认弹出时程序行为正常。
- 截图后切回原来的应用（设置开启时）；文字识别/翻译窗口不被前台应用盖住。
- 菜单栏图标深浅色；录制中红点与计时；左键停止、右键菜单。
- 全屏应用（如全屏的 Safari）上能截图、录屏。
- macOS 11–12.2 的老路径（CGWindowListCreateImage、CGDisplayStream）有条件时测一次。

## Windows 专项

- Win7（x86 与 x64 各一台，未装任何运行库更新）：能启动；截图、标注、贴图、文字识别；录屏走 GDI 路径（光标可能闪）；翻译需要系统已装 KB3140245 才能用 TLS 1.2。
- Win8.1、Win10 1809、Win10 22H2、Win11 24H2/25H2：基本流程。
- 混合 DPI 多屏：截图层、贴图、录屏控制条、按键浮层的位置与尺寸。
- 前台焦点：快捷键或托盘触发后截图层能拿到键盘；连按两下 Alt 不弹系统菜单。
- 截光标下窗口：Chrome、Edge、UWP（设置、计算器）窗口不出黑屏。
- 录屏：Intel/NVIDIA/AMD 显卡硬件编码；没有硬件编码时退回软件；N 版或服务器没装 Media Foundation 时提示并能改录 GIF；DXGI 在副屏/独显/旋转屏上；录制中切换默认音频设备；UAC 弹窗或改分辨率时不中断。
- Win10 2004 前后：控制条、长截图面板是否进画面。
- 「在所有桌面显示」（未公开接口）在 Win10、Win11 各测一次。
- ARM64 版（Win11 ARM 设备）：启动、截图、文字识别速度。
- 服务器版（2012 R2 / 2016 / 2022 带桌面体验）：启动与截图。

## Mac 窗口截图几何诊断

截窗口（单击选中窗口、截取光标下窗口、多窗口）出了位置或尺寸问题时，用本机装好授权的那份（或同一证书签名的本地构建）跑：

```bash
open -n -W build/LemonShot.noindex/LemonShot.app --args --diagnose-windows /tmp/diag-windows.txt
open -n -W build/LemonShot.noindex/LemonShot.app --args --diagnose-offscreen /tmp/diag-offscreen.txt
```

必须用 `open` 启动（屏幕录制授权按应用算，命令行直接跑会算到终端头上）。只写几何数字，不存画面。
- `--diagnose-windows`：屏幕上每个普通窗口的 CGWindowList 框、SCWindow.frame、过滤器 contentRect、出图尺寸与不透明区域，旧方式（desktopIndependentWindow）与现用方式分别和冻结画面比相似度（被别的窗口挡住时低是正常的）。
- `--diagnose-offscreen`：自建画着色块的测试窗口（放在最下层，会在桌面空白处闪一下），摆在屏内、伸出屏幕各边、跨屏、挂一个比主窗口宽的子窗口，量色块在返回画面里的位置，算出实际缩放与偏移。现用方式应全部是缩放 1、偏移与覆盖区域一致。

## Mac 截图层释放检查

截图层收起后，每屏的窗口、视图、会话、冻结画面必须全部释放（一块 5K 屏的冻结画面加窗口缓存就有一两百 MB）。GitHub 实测 macOS 每次都跑：

```bash
build/LemonShot.noindex/LemonShot.app/Contents/MacOS/LemonShot --diagnose-capture-release
```

- 在真正的 `NSApp.run` 事件循环里跑，鼠标、键盘事件用 `postEvent` 排进队列由 AppKit 分发，和用户真实操作走同一条路。分发途中抛出的 Objective-C 异常会被 AppKit 接住、程序不崩，但沿途 Swift 代码的释放被跳过，截图层就留在内存里。直接调视图的事件方法测不出这类问题。
- 默认用假画面，截图层全透明、不激活本应用，不需要权限、不碰剪贴板。用法：打开后按 Esc；框选后鼠标移进选区和边角（移动、拉伸光标）；拖动选区、拉伸角后复制；画矩形后复制；开始输入文字后按 Esc。
- `--real`：走真实截屏流程，多出单击窗口后复制的用法。要屏幕录制授权，用 `open -n -W --stdout <文件> LemonShot.app --args --diagnose-capture-release --real` 启动同证书签名的构建。屏幕会像截图时一样定格几次。
- `--pause`：有没释放的就停住 600 秒并打印对象地址，用 `heap`、`leaks --traceTree=<地址>` 查是谁拿着。构建要带 `com.apple.security.get-task-allow`。
- 已知教训：不要从 Swift 调系统私有方法。macOS 27.2 的 `+[NSCursor _moveCursor]` 还在（`respondsToSelector` 为真），但一调就抛异常。以前每次截图只要鼠标进过选区，就会漏掉一整屏，两天涨到 2 GB。光标现在只用公开接口（macOS 15 起的 `frameResize`），系统没有的「移动」光标自己画。

## Mac 自动更新端到端

`--diagnose-update` 不建界面，走和菜单「检查更新…」同一套代码：（先看更新目录里有没有上次下好的）检查 → 下载 → 核对大小与 SHA-256 → 解压、核对包名/版本/签名 →（`--apply`）交给替换脚本。每一步打印出来，详细过程同时写进 `<更新目录>/update.log`。

```bash
LEMONSHOT_UPDATE_BASE=http://127.0.0.1:8765/releases/ \
LEMONSHOT_UPDATE_PUBKEY=<测试公钥 base64> \
LEMONSHOT_UPDATE_DIR=<临时目录>/updates.noindex \
<临时目录>/x.noindex/LemonShot.app/Contents/MacOS/LemonShot --diagnose-update [--apply <临时目录>/x.noindex/LemonShot.app] [--no-relaunch]
```

- 只在临时目录（放在名字以 `.noindex` 结尾的目录里）的 App 副本上做，**不要碰 /Applications/LemonShot.app**；测完 `lsregister -u` 注销副本并删掉。
- 旧版本、新版本分别用 `LEMONSHOT_VERSION_FULL=0.1.0.1 LEMONSHOT_RELEASE_BUILD=1 scripts/build-macos.sh` 这样构建（不是正式构建只会报「不能自动替换」）；新版本用 `ditto -c -k --keepParent` 打成 `releases/<版本>/LemonShot-<版本>-macOS.zip`，清单 `releases/latest.json` 用测试私钥签名写 `latest.json.sig`，`python3 -m http.server` 当更新源。
- `LEMONSHOT_UPDATE_DIR` 把更新目录指到临时目录，免得在本机真正的 `~/Library/Caches/LemonShot/updates.noindex/` 留下测试版本。
- `--apply <App 路径>`：替换脚本等本进程退出后把该路径换成新版本（日志里「已替换」「替换完成」）；`--no-relaunch`：换完不 `lsregister`、不打开。
- 退出码：0 新版本已下载并核对（`--apply` 时替换脚本已接手），2 已是最新，1 出错或不能自动替换。
- 目录不可写时会弹系统管理员密码框（`osascript … with administrator privileges`），取消后应留在「已准备好」、日志写「没有拿到管理员权限」。这一项只能人在电脑前测。

## Windows 自动更新端到端

`--diagnose-update` 不建界面，走和托盘「检查更新…」同一套代码：检查（各来源取清单并验签）→ 下载 → 核对大小与 SHA-256 →（`--apply`）改名 + 复制替换。每一步打印到标准输出，详细过程同时写进 `<更新目录>\update.log`。

```powershell
$env:LEMONSHOT_UPDATE_BASE = "http://127.0.0.1:8765/releases/"
$env:LEMONSHOT_UPDATE_PUBKEY = "<测试公钥 base64>"
$env:LEMONSHOT_UPDATE_DIR = "<临时目录>\updates"   # 可不设：exe 旁有 portable 文件时用 exe 旁的 data\updates
$p = Start-Process <临时目录>\LemonShot.exe -ArgumentList "--diagnose-update","--apply","<临时目录>\LemonShot.exe","--no-relaunch" `
     -NoNewWindow -PassThru -Wait -RedirectStandardOutput out.txt
```

- 输出：标准输出被重定向（文件、管道）时直接写 UTF-8；在 cmd / PowerShell 里直接运行时附加到父进程的控制台（GUI 程序，PowerShell 不会等它结束，要看退出码就用上面的 `Start-Process -Wait` 或 `cmd /c`）。最后一行固定是 `result=<ok|up-to-date|unsupported|network|verify|disk|install>`。
- 退出码（与 Mac 端一致）：0 新版本已下载并核对（给了 `--apply` 时也替换好了），2 已是最新，1 出错或不能自动替换。
- 开发构建发现新版本只报不能自动替换（`result=unsupported`，退出码 1），不下载；端到端测试要用正式构建（`LEMONSHOT_VERSION_FULL=0.1.0.1 LEMONSHOT_RELEASE_BUILD=1 scripts/build-windows.sh x86_64`）。`--apply <exe>` 只替换给定的 exe（可以是正在运行的自己：运行中的 exe 改名为 `.old` 再复制新 exe，失败回滚），不走管理员权限；`--no-relaunch`：换完不启动 `<exe> --wait-pid <PID>`。
- 整套自动跑：`pwsh -File scripts/test-update-windows.ps1 -Exe <正式构建的 exe> [-Python python] [-Port 8765] [-Keep]`。只要 Python 3.7+ 标准库（Ed25519 签名是纯 Python 实现，随机生成测试密钥），不访问外网，在临时目录的 exe 副本（绿色版）上测：验签不过、安装包核对不过、连不上、正常替换正在运行的自己、已下好不重下、换上去的新 exe 能运行。
- 只能人在电脑前测的：放在 `C:\Program Files` 下（目录不可写）点「更新并重启」→ UAC 弹窗点「是」应以普通权限打开新版本、`.old` 已删；点「否」应 toast「没能装上新版本，可以到官网下载安装」（`update.installFailed`），关于页状态为「检查更新失败：替换应用失败」，菜单里仍有「更新并重启」。还有托盘菜单、提示卡片（截图层/录屏时收起、「稍后」本次不再弹）、更新后 toast「已更新到…」。
