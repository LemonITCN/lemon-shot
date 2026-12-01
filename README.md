# LemonShot

小而精的截图录屏工具，Windows 与 macOS 体验一致，永久免费。

官网与下载：**https://lemon-shot.lemonit.cn**（国内外都走 CDN）。macOS 下载 DMG；Windows 下载 exe，直接运行不用安装（一般电脑选 x64，32 位系统选 x86，骁龙等 ARM 电脑选 ARM64）。装好后自动检查更新，后台下好新版本，点「更新并重启」即可（[docs/update.md](docs/update.md)）。

截图、标注、贴图、长截图、带壳截图、取色、文字识别、截图翻译、录屏（同时录麦克风和系统声音）、录音。

## 支持的系统

| 平台 | 版本 | 架构 |
|---|---|---|
| macOS | 11 Big Sur 及以上 | Apple 芯片、Intel（通用包） |
| Windows | 7 SP1、8、8.1、10、11，Server 2008 R2 及以上 | x86、x64；ARM64（Windows 10/11） |

## 目录

| 目录 | 内容 |
|---|---|
| `lemon-shot-macos/` | macOS 版，Swift + AppKit |
| `lemon-shot-windows/` | Windows 版，C++ + Win32 + Direct2D，单个 exe |
| `lemon-shot-core/` | 两端共用的 C++ 内核（截图选区与标注编辑、长截图拼接、图像处理、GIF 编码、颜色）和共用资源（设置默认值、快捷键、中英文文案、界面令牌、图标） |
| `docs/` | 功能与界面契约：两端按同一份契约实现，改功能先改契约；自动更新见 `docs/update.md` |
| `website/` | 官网（Astro 静态站，中英双语），发布到腾讯云 COS，见下面「官网」 |
| `scripts/` | 构建脚本 |

## 构建

两端都在 Mac 上构建。

```bash
scripts/build-macos.sh
```

产物 `build/LemonShot.noindex/LemonShot.app`，加 `--dmg` 另出 `dist/macos/` 下的 DMG 和 zip，加 `--install` 装到 `/Applications`。应用放在 `.noindex` 目录里，系统不会把构建目录里的那份也登记进启动台和应用库。签名优先用 `LEMONSHOT_SIGN_IDENTITY`，其次钥匙串里的开发者证书，都没有才临时签名（临时签名的应用每次重新编译，屏幕录制等权限都会失效）。开发时也可以用 Xcode 打开 `lemon-shot-macos/Package.swift`。

```bash
scripts/build-windows.sh
```

产物 `dist/windows/LemonShot-x86.exe`、`LemonShot-x64.exe`、`LemonShot-arm64.exe`。首次运行会自动下载 [llvm-mingw](https://github.com/mstorsjo/llvm-mingw) 交叉编译工具链（约 210 MB，缓存在 `~/Library/Caches/LemonShot/build-tools`）。x86/x64 版链接系统自带的 msvcrt，Windows 7 不需要额外安装运行库。

```bash
scripts/build-core-tests.sh
```

编译并运行内核单元测试。

## 自动构建与发布

每次推送到 `main` 或提交 PR，[GitHub Actions](.github/workflows/build.yml) 会：

- 构建 macOS 通用包（DMG、zip）和 Windows x86 / x64 / ARM64 三个 exe，并检查 exe 不调用 Windows 7 没有的系统函数；
- 在 macOS 15、macOS 26（Apple 芯片与 Intel）、Windows Server 2022 / 2025（x64、x86）、Windows 11 ARM 上运行内核单元测试和自测截图，在 Ubuntu（x64、ARM64）上运行内核单元测试；
- 把两端自测截图并排生成对照页（构建产物 `selftest-compare`）。

全部实测通过后自动发布 [Release](https://github.com/LemonITCN/lemon-shot/releases)，版本号为「内核版本号.构建序号」（如 `0.1.0.6`），标为最新版，附 macOS DMG 和 Windows x64 / x86 / ARM64 三个 exe。推送 `v` 开头的标签（如 `v0.2.0`）时按标签版本号发布。

在仓库 Secrets 里配置 `MACOS_CERTIFICATE_P12`、`MACOS_CERTIFICATE_PASSWORD`、`MACOS_SIGN_IDENTITY` 后用开发者证书签名，再配置 `APPLE_NOTARY_KEY_P8`、`APPLE_NOTARY_KEY_ID`、`APPLE_NOTARY_ISSUER_ID` 后自动公证；不配置时为临时签名，从网上下载后需要在「隐私与安全性」里允许打开。

## 发布到腾讯云 COS 与自动更新

Release 发布后，同一批安装包和签过名的更新清单 `latest.json` 推到腾讯云 COS 桶 `lemon-shot-portal-1255447022`（北京），经 CDN 域名 `lemon-shot.lemonit.cn` 对外：官网下载、客户端自动更新都从这里取，GitHub Releases 只做备用来源。脚本 `scripts/publish-cos.py` 只用 Python 标准库和 openssl。

需要的仓库 Secrets：`TENCENTCLOUD_SECRET_ID`、`TENCENTCLOUD_SECRET_KEY`（能写这个桶的子账号密钥；加上 `cdn:PurgeUrlsCache`、`cdn:PurgePathCache` 权限后发布完会自动刷新 CDN）、`UPDATE_SIGNING_KEY`（更新清单 Ed25519 私钥）。

版本号由 `scripts/version.sh` 统一计算：推送 main 为「内核版本.构建序号」，本机构建为「内核版本.0」（本机构建只提示新版本，不会被自动替换）。

## 官网

```bash
cd website && npm install && npm run dev
```

`website/` 下有改动推到 main 时，[Website 工作流](.github/workflows/website.yml)构建并发布到同一个 COS 桶（每次发版后也会重建一次）。版本号、下载链接、更新记录在页面运行时读 `/releases/index.json`，不用为发版重新发布官网。

- 换产品做同款官网：复制 `website/`，改 `site.config.ts`（名称、域名、颜色）、`src/i18n/` 文案、`src/assets/shots/` 截图。
- 加语言：复制 `src/i18n/zh-Hans.ts` 翻译成新文件，在 `site.config.ts` 的 `locales` 加一项。
- 截图用的是两端 `--selftest` 渲染的真实界面：`python3 website/scripts/import-shots.py --platform mac --lang zh-Hans <自测输出目录>`。
- 更新说明的英文：CI 机器翻译，`website/changelog.en.json` 里的人工译文优先。

## 自测截图

两端都支持离屏渲染全部界面状态，用来对照两端界面是否一致：

```bash
scripts/selftest-macos.sh out/mac
```

```bash
LemonShot-x64.exe --selftest out\win
```

## 许可

MIT。第三方组件见 `lemon-shot-core/resources/ICONS-LICENSE` 与 `lemon-shot-core/third_party/`。
