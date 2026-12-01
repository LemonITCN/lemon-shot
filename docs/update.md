# 自动更新

发现新版本 → 后台下载并校验 → 右上角提示「新版本已准备好」→ 点「更新并重启」→ 几秒后以新版本重新打开。
Mac 不用打开 DMG 拖拽，Windows 不用重新下载 exe。两端行为一致，验签、版本比较、清单解析、下载地址都在内核（`lemonshot_extras.h`「自动更新」一节）。

## 1. 版本号

- 完整版本号 = `scripts/version.sh` 的第一行：CI 推送 main 为「内核版本.构建序号」（`0.1.0.14`，构建序号 = `GITHUB_RUN_NUMBER`），推送 `v*` 标签为标签版本（`0.2.0`，打标签前先把 `lemon-shot-core/src/internal.h` 的内核版本改成同一个），PR 与本机构建为「内核版本.0」。
- 编进内核：`LEMONSHOT_VERSION_FULL`、`LEMONSHOT_RELEASE_BUILD`（两端构建脚本传）。代码里一律用 `ls_version_full()` 取版本号显示和比较；Mac `CFBundleShortVersionString`、Windows exe 文件属性里的版本号同样是它。
- `ls_version_is_release()` 为 0（本机 / PR 构建）时**不自动替换**：照样检查，发现新版本只提示「发现新版本」+「去官网下载」，免得本机调试的那份被 Release 覆盖。
- 比较：`ls_version_compare` 按段比数字。清单版本**比自己新**才算有更新。

## 2. 发布与清单

每次 CI 发布 Release（`.github/workflows/build.yml` 的 `release` 任务）都附上：

| Release 附件 | 内容 |
|---|---|
| `LemonShot-<版本>-macOS.dmg` | Mac 首次安装（官网下载） |
| `LemonShot-<版本>-macOS.zip` | Mac 升级包（zip 里就是 `LemonShot.app`） |
| `LemonShot-<版本>-Windows-x64.exe` 等 | Windows 单 exe（首次下载与升级都用它） |
| `latest.json` / `latest.json.sig` | 更新清单（下面格式）与它原始字节的 Ed25519 签名（base64），`scripts/make-update-manifest.py` 生成 |

官网服务器（私有仓库 `lemon-product-portal`，启动器每 10 分钟从 GitHub 同步一次，也可在服务器上手动执行 `lemon-shot/sync-shot-release.sh`）把它们放到 `lemon-shot/runtime/releases/`，对外地址 `https://product.lemonit.cn/lemon-shot/releases/`：

| 路径 | 内容 | 缓存 |
|---|---|---|
| `<版本>/<安装包>` | 最近 5 个版本的安装包（服务器先核对 SHA-256） | 永久（路径带版本，内容不变） |
| `latest.json` / `latest.json.sig` | 最新版本的清单（服务器先验签，安装包全部到齐才换上） | 不缓存 |
| `index.json` | 全部历史版本（官网「更新记录」用），每项同清单格式；不在服务器上的老版本安装包带 `url` 指向 GitHub | 不缓存 |

```jsonc
{
  "schema": 1,
  "product": "LemonShot",
  "version": "0.1.0.14",
  "tag": "v0.1.0.14",
  "commit": "21bd4c8…",
  "publishedAt": "2026-12-01T08:00:00Z",
  "notes": { "zh-Hans": ["提交说明一行一条"], "en": ["machine-translated line"] },
  "assets": {
    "macos":         { "name": "LemonShot-0.1.0.14-macOS.zip",        "size": 4200000,  "sha256": "…" },
    "macos-dmg":     { "name": "LemonShot-0.1.0.14-macOS.dmg",        "size": 2300000,  "sha256": "…" },
    "windows-x64":   { "name": "LemonShot-0.1.0.14-Windows-x64.exe",   "size": 15600000, "sha256": "…" },
    "windows-x86":   { "name": "LemonShot-0.1.0.14-Windows-x86.exe",   "size": 15400000, "sha256": "…" },
    "windows-arm64": { "name": "LemonShot-0.1.0.14-Windows-ARM64.exe", "size": 14400000, "sha256": "…" }
  }
}
```

- 签名私钥在仓库 Secrets `UPDATE_SIGNING_KEY`（32 字节种子 base64），备份在维护者电脑「文稿/LemonShot-更新签名密钥」；公钥编在 `lemon-shot-core/src/update.cpp`，官网服务器的 `lemon-shot/product.json` 里也有一份（同步时验签）。**验签不过的清单一律不认**，所以走 http、走 GitHub 都安全。
- 更新说明默认取这次发布包含的提交标题；要写给用户看的正式说明时，改 `.github/release-notes.txt`（第一行 `since: <上一个版本的标签>`，然后中文一行一条，可选 `---` 之后同样条数的英文），只对紧接那个标签的这一次发布生效。
- 没有人工英文时，英文更新说明由 CI 机器翻译（微软 → 谷歌免费接口），翻译失败时 `en` 用中文原文；官网展示时 `lemon-product-portal/lemon-shot/changelog.en.json` 的人工译文优先。

## 3. 检查与下载

- 来源按顺序（`ls_update_source_count` / `ls_update_url`）：① `https://product.lemonit.cn/lemon-shot/releases/` ② GitHub Releases ③ `http://product.lemonit.cn/lemon-shot/releases/`（Windows 7 没开 TLS 1.2 时用）。每个来源先取 `latest.json` 和 `latest.json.sig`，交给 `ls_update_parse`；验签不过或连不上就换下一个。
- 安装包先从拿到清单的那个来源下，失败再按顺序试其他来源。下到 `<更新目录>/<版本>/<文件名>.part`，60 秒没有新数据算卡住换来源；下完核对大小和 SHA-256（`ls_sha256`，整个文件读进内存，最大 20 MB 级），对了才改名去掉 `.part`。不对就删掉，报 `update.error.verify`。
- 更新目录：Mac `~/Library/Caches/LemonShot/updates.noindex/`（`.noindex` 免得聚焦把解压出来的 App 登记成第二个 LemonShot）；Windows `%LOCALAPPDATA%\LemonShot\updates\`（绿色版为 exe 旁 `data\updates\`）。只留最新一个版本的目录，其他删掉。日志追加写 `<更新目录>/update.log`（时间、来源、结果、错误），超过 256 KB 时清空重写。
- 时机：`update.auto`（默认开）时启动 30 秒后检查一次，之后每 6 小时一次；有新版本且能自动替换就立即在后台下载。关掉后只在手动「检查更新」时检查（手动检查发现新版本照样下载）。
- 启动时如果更新目录里已经有**比自己新且校验过**的安装包（上次下好没装），直接进入「已准备好」。
- 网络：Mac `URLSession`（`ephemeral`，不走缓存，User-Agent `LemonShot/<版本> (macOS <系统版本>)`）；Windows `WinHTTP`（同翻译：显式开 TLS 1.2，User-Agent `LemonShot/<版本> (Windows <系统版本>; <架构>)`），都跟随跳转。

## 4. 状态

`idle` 未检查 · `checking` 检查中 · `upToDate` 已是最新 · `available` 有新版本但不能自动替换（本机构建、位置不对）· `downloading`（百分比）· `ready` 已下载并校验 · `applying` 正在替换 · `error`（原因）

| 状态 | 偏好设置「关于」页的状态文字 |
|---|---|
| checking | `update.status.checking` |
| upToDate | `update.status.upToDate` |
| available | `update.status.available` + 下一行灰字说明为什么不能自动更新（`update.unsupported.dev` / `update.unsupported.location`） |
| downloading | `update.status.downloading` |
| ready | `update.status.ready` |
| applying | `update.status.applying` |
| error | `update.status.error`，`{reason}` 为 `update.error.network` / `verify` / `disk` / `install` |

自动检查出错不打扰用户（只记日志、关于页显示）；手动检查（菜单「检查更新…」）的结果用 toast 告诉用户：已是最新 → `update.status.upToDate`；出错 → `update.status.error`；有新版本 → 开始下载，下好弹提示卡片。

## 5. 界面（两端一致）

### 5.1 提示卡片（`ready` / `available`）

- 主屏右上角（Mac 菜单栏下方、Windows 工作区右上角），距屏幕边 16pt。宽 340pt，高随内容；`popoverBg` 底，圆角 `popover.radius`，1pt `border` 边，自己画阴影（同工具栏阴影参数）。不抢焦点、不进截图/录屏画面，置顶。截图层、录屏期间不显示，结束后再显示。
- 内容：左侧 40pt 应用图标；右侧标题 `update.readyTitle`（`title` 字号、semibold，`text` 色）；下面最多 3 行更新说明（`ls_update_info.notes` 的前 3 行，`caption` 字号 `textSecondary`，每行单行截断加 …，多于 3 行时第 3 行末尾截断）；最下面一行按钮右对齐：「更新内容」（文字链接样式，打开官网更新记录：中文 `https://product.lemonit.cn/lemon-shot/changelog/`，英文 `https://product.lemonit.cn/lemon-shot/en/changelog/`）、`update.later`（普通按钮）、`update.restart`（`accent` 主按钮）。
- `available`（不能自动替换）时标题用 `update.availableTitle`，主按钮换成 `update.download`（打开官网首页），不显示「更新内容」以外的说明。
- 「稍后」：本次运行不再弹这个版本；下次启动或又有更新的版本时再弹。卡片右上角不放关闭按钮。

### 5.2 菜单

- 「关于 LemonShot」下面加「检查更新…」（`menu.checkUpdate`）。
- `ready` 时菜单最顶上加「更新并重启（0.1.0.14）」（`menu.restartToUpdate`）+ 分隔线。

### 5.3 偏好设置「关于」页

版本号下面一行状态文字（`caption` 字号 `textSecondary`，居中；`ready`、`available` 时用 `accent` 色）+ 一个按钮：平时「检查更新」，`ready` 时「更新并重启」，`checking` / `downloading` / `applying` 时按钮禁用。链接行下面加一行开关「自动下载更新」（`update.auto`，行尾 `info` 图标显示 `update.autoInfo`）。

### 5.4 更新并重启

1. 正在截图、录屏、录音、长截图时不更新，toast `update.busy`。
2. 状态变 `applying`，按下面平台做法替换，然后正常退出（保存贴图库、状态等，和「退出 LemonShot」同一条路径）。
3. 替换失败（权限、UAC 或管理员密码框被取消等）：toast `update.installFailed`，留在 `ready`，关于页状态为 `update.status.error` + `update.error.install`。
4. 新版本启动后发现 `state.json` 里的 `lastRunVersion` 比自己旧，toast `update.updated`；然后把 `lastRunVersion` 写成自己。

## 6. 平台做法

### Mac

- 能自动替换的条件：正式构建；App 不在 `AppTranslocation`（从下载目录直接打开的）路径里；App 用证书签名（不是临时签名）。不满足时为 `available` + `update.unsupported.location` / `update.unsupported.dev`。
- 下好 zip 后：`/usr/bin/ditto -x -k` 解压到 `<更新目录>/<版本>/stage/`；核对 `LemonShot.app` 的 `CFBundleIdentifier` = `cn.lemonit.shot`、`CFBundleShortVersionString` = 清单版本；用 Security 框架核对签名：`SecStaticCodeCheckValidity(新 App, kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode, 当前进程的 designated requirement)`（`SecCodeCopySelf` + `SecCodeCopyDesignatedRequirement`）。不满足 = `update.error.verify`，删掉 stage。去掉隔离属性（`xattr -dr com.apple.quarantine`）。这一步在下载完成时就做，`ready` 表示 stage 里的新 App 已核对过。
- 替换：写一个 `/bin/sh` 脚本到更新目录并脱离启动（`Process`，父进程退出后继续跑）：等当前进程退出（最多 20 秒）→ 把旧 App 挪到 `<更新目录>/old-<旧版本>.app` → 把新 App 挪到旧 App 原来的位置（跨卷时 `ditto` 后删源）→ 失败就把旧 App 放回 → `lsregister -f` 新位置 → `open` 新 App → 删掉旧 App 备份和 stage。日志写 `update.log`。
- 旧 App 所在目录不可写（非管理员账号装在 /Applications）时，脚本用 `osascript -e 'do shell script "…" with administrator privileges'` 执行（系统弹密码框）；用户取消 = `update.error.install`，留在 `ready`。
- 签名要求不变，屏幕录制、辅助功能等授权全部保留。

### Windows

- 能自动替换的条件：正式构建。升级包 = 同架构的 exe（编译时定：ARM64 → `windows-arm64`，x64 → `windows-x64`，x86 → `windows-x86`）。
- 替换（exe 路径 = `GetModuleFileNameW`）：`MoveFileExW(exe, exe + ".old", MOVEFILE_REPLACE_EXISTING)`（运行中的 exe 可以改名）→ `CopyFileW(新 exe, exe)` → 失败就把 `.old` 改回 → 启动 `exe --wait-pid <当前 PID>` → 正常退出。exe 名字和位置不变（开机启动、快捷方式继续有效）。
- 新进程带 `--wait-pid` 时，先等那个进程退出（最多 15 秒）再抢单实例互斥量；每次启动在后台删掉 exe 旁的 `.old`（删不掉就下次再删）。
- 目录没有写权限（如放在 Program Files）：用 `ShellExecuteExW` + `runas` 以管理员身份启动下载好的新 exe：`--apply-update "<目标 exe>" <当前 PID>`；它不进单实例、不建界面，等旧进程退出后做同样的改名 + 复制，再用 `explorer.exe "<目标 exe>"` 以普通权限启动新版本，然后退出。用户在 UAC 里点「否」= `update.error.install`。

## 7. 测试

- 内核：`lemon-shot-core/tests/test_update.cpp`（RFC 8032 向量、篡改清单、语言回退、地址）。
- 端到端：设环境变量 `LEMONSHOT_UPDATE_BASE`（如 `http://127.0.0.1:8765/releases/`）、`LEMONSHOT_UPDATE_PUBKEY`（测试公钥 base64，只在设了 BASE 时生效）、`LEMONSHOT_UPDATE_DIR`（更新目录换到临时目录），以及构建时 `LEMONSHOT_VERSION_FULL` / `LEMONSHOT_RELEASE_BUILD=1`，本地起 `python3 -m http.server` 放一份测试密钥签的清单和安装包。Mac 端只在临时目录里的 App 副本上测，**不要碰 /Applications/LemonShot.app**。
- 诊断开关（两端一致）：`LemonShot --diagnose-update [--apply <App 或 exe 路径>] [--no-relaunch]`，无界面走检查 → 下载 → 校验 →（可选）替换。退出码 0 = 已下好并核对（加 `--apply` 时替换已接手），2 = 已是最新，1 = 出错或不能自动替换（开发构建同样不下载，报 1）。
- 自测截图：`update-card`（`ready` 卡片，假版本 `0.1.0.99`、三行假说明）、`update-card-available`、`prefs-about`（状态 `upToDate`）。
