<#
自动更新端到端测试（Windows，docs/update.md 7、docs/testing.md「Windows 自动更新诊断」）：
  在临时目录放一份被测 exe 的副本（旁边放 portable 文件，更新目录就在副本旁的 data\updates，不碰 %LOCALAPPDATA%），
  用随机生成的测试密钥签几份清单，本地起 python -m http.server，
  再用 LemonShot.exe --diagnose-update [--apply <副本自己>] --no-relaunch 走一遍检查 → 下载 → 校验 → 替换，核对结果。
用法：
  pwsh -File scripts/test-update-windows.ps1 -Exe dist\LemonShot-x64.exe [-Python python] [-Port 8765] [-Keep]
需要：Windows、Python 3.7+（只用标准库：Ed25519 签名是纯 Python 实现，起 http 服务用 python -m http.server）。不访问外网。
被测 exe 必须是正式构建（开发构建发现新版本只报「不能自动替换」、不下载），版本号小于 99.0.0.1，例如：
  LEMONSHOT_VERSION_FULL=0.1.0.1 LEMONSHOT_RELEASE_BUILD=1 scripts/build-windows.sh x86_64
-Keep 保留临时目录便于查看。
退出码：0 全部通过，1 有失败。
#>
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [string]$Python = "python",
    [int]$Port = 8765,
    [switch]$Keep
)
$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2

$Exe = (Resolve-Path $Exe).Path
Remove-Item Env:LEMONSHOT_UPDATE_DIR -ErrorAction SilentlyContinue  # 用副本旁的 data\updates（绿色版），测绿色版的更新目录
$work = Join-Path ([IO.Path]::GetTempPath()) ("lemonshot-update-e2e-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
$app = Join-Path $work "app"
$web = Join-Path $work "web"
New-Item -ItemType Directory -Force $app, $web | Out-Null
$appExe = Join-Path $app "LemonShot.exe"
Copy-Item $Exe $appExe
New-Item -ItemType File (Join-Path $app "portable") | Out-Null
$updates = Join-Path $app "data\updates"

# 「新版本」：原 exe 末尾追加一段数据（PE 尾部的附加数据不影响运行），内容不同才看得出替换过
$Version = "99.0.0.1"
$assetName = "LemonShot-$Version-Windows-test.exe"
$asset = Join-Path $work $assetName
Copy-Item $Exe $asset
$tail = [Text.Encoding]::ASCII.GetBytes("LEMONSHOT-UPDATE-E2E-" + [Guid]::NewGuid().ToString("N"))
$fs = [IO.File]::Open($asset, [IO.FileMode]::Append)
$fs.Write($tail, 0, $tail.Length)
$fs.Close()

# 签名与清单：纯 Python 的 Ed25519（RFC 8032 参考实现，先跑 RFC 测试向量自检）
$toolPy = Join-Path $work "tool.py"
$py = @'
# 自动更新端到端测试的辅助脚本：纯 Python 的 Ed25519 签名（RFC 8032 参考实现）+ 生成测试清单。
import base64, hashlib, json, os, shutil, sys

P = 2**255 - 19
Q = 2**252 + 27742317777372353535851937790883648493
D = -121665 * pow(121666, P - 2, P) % P
SQRT_M1 = pow(2, (P - 1) // 4, P)

def inv(x): return pow(x, P - 2, P)

def add(a, b):
    A = (a[1] - a[0]) * (b[1] - b[0]) % P
    B = (a[1] + a[0]) * (b[1] + b[0]) % P
    C = 2 * a[3] * b[3] * D % P
    Dd = 2 * a[2] * b[2] % P
    E, F, G, H = B - A, Dd - C, Dd + C, B + A
    return (E * F % P, G * H % P, F * G % P, E * H % P)

def mul(s, pt):
    r = (0, 1, 1, 0)
    while s > 0:
        if s & 1: r = add(r, pt)
        pt = add(pt, pt)
        s >>= 1
    return r

def recover_x(y, sign):
    x2 = (y * y - 1) * inv(D * y * y + 1) % P
    x = pow(x2, (P + 3) // 8, P)
    if (x * x - x2) % P != 0: x = x * SQRT_M1 % P
    if (x & 1) != sign: x = P - x
    return x

GY = 4 * inv(5) % P
GX = recover_x(GY, 0)
G = (GX, GY, 1, GX * GY % P)

def compress(pt):
    zi = inv(pt[2])
    x, y = pt[0] * zi % P, pt[1] * zi % P
    return (y | ((x & 1) << 255)).to_bytes(32, "little")

def expand(seed):
    h = hashlib.sha512(seed).digest()
    a = int.from_bytes(h[:32], "little")
    a &= (1 << 254) - 8
    a |= 1 << 254
    return a, h[32:]

def public_key(seed): return compress(mul(expand(seed)[0], G))

def sign(seed, msg):
    a, prefix = expand(seed)
    A = compress(mul(a, G))
    r = int.from_bytes(hashlib.sha512(prefix + msg).digest(), "little") % Q
    R = compress(mul(r, G))
    h = int.from_bytes(hashlib.sha512(R + A + msg).digest(), "little") % Q
    return R + ((r + h * a) % Q).to_bytes(32, "little")

def b64(b): return base64.b64encode(b).decode()

def write_release(root, base, version, asset_src, asset_name, seed, sha_override=None):
    d = os.path.join(root, base)
    os.makedirs(os.path.join(d, version), exist_ok=True)
    shutil.copyfile(asset_src, os.path.join(d, version, asset_name))
    data = open(asset_src, "rb").read()
    sha = sha_override or hashlib.sha256(data).hexdigest()
    entry = {"name": asset_name, "size": len(data), "sha256": sha}
    manifest = {
        "schema": 1, "product": "LemonShot", "version": version, "tag": "v" + version,
        "commit": "test", "publishedAt": "2026-12-01T00:00:00Z",
        "notes": {"zh-Hans": ["测试说明一", "测试说明二"], "en": ["Test note one", "Test note two"]},
        "assets": {k: entry for k in ("windows-x64", "windows-x86", "windows-arm64", "macos")},
    }
    body = json.dumps(manifest, ensure_ascii=False, indent=2).encode("utf-8")
    open(os.path.join(d, "latest.json"), "wb").write(body)
    open(os.path.join(d, "latest.json.sig"), "w").write(b64(sign(seed, body)))
    return body

def main():
    cmd = sys.argv[1]
    if cmd == "selftest":
        # RFC 8032 7.1 TEST 1 / TEST 2
        s1 = bytes.fromhex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
        assert public_key(s1).hex() == "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
        assert sign(s1, b"").hex() == ("e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
        s2 = bytes.fromhex("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
        assert public_key(s2).hex() == "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"
        assert sign(s2, bytes([0x72])).hex() == ("92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")
        print("ed25519 ok")
        return
    if cmd == "make":
        # make <web 根目录> <新版本> <安装包> <安装包文件名> → 标准输出打印测试公钥（base64）
        root, version, asset, name = sys.argv[2:6]
        seed, other = os.urandom(32), os.urandom(32)
        write_release(root, "releases", version, asset, name, seed)
        # 验签不过：同一份清单换一把钥匙签
        body = write_release(root, "releases-badsig", version, asset, name, seed)
        open(os.path.join(root, "releases-badsig", "latest.json.sig"), "w").write(b64(sign(other, body)))
        # 安装包核对不过：清单签名正确，但 SHA-256 不对
        write_release(root, "releases-badsha", version, asset, name, seed, sha_override="0" * 64)
        # 已是最新：清单版本比当前旧
        write_release(root, "releases-old", "0.0.0.1", asset, name, seed)
        print(b64(public_key(seed)))
        return
    raise SystemExit("用法：tool.py selftest | make <根目录> <版本> <安装包> <文件名>")

main()
'@
[IO.File]::WriteAllText($toolPy, $py, (New-Object Text.UTF8Encoding $false))
& $Python $toolPy selftest
if ($LASTEXITCODE -ne 0) { Write-Error "Ed25519 自检失败"; exit 1 }
$pub = (& $Python $toolPy make $web $Version $asset $assetName | Select-Object -Last 1).Trim()
if ($LASTEXITCODE -ne 0 -or -not $pub) { Write-Error "生成测试清单失败"; exit 1 }

$script:fail = 0
function Check([bool]$cond, [string]$what) {
    if ($cond) { Write-Host "通过：${what}" } else { Write-Host "失败：${what}"; $script:fail++ }
}
function Hash([string]$path) { (Get-FileHash -Algorithm SHA256 $path).Hash }

function Invoke-Diag([string]$exePath, [string]$base, [string[]]$extra, [string]$name) {
    $env:LEMONSHOT_UPDATE_BASE = $base
    $env:LEMONSHOT_UPDATE_PUBKEY = $pub
    $out = Join-Path $work "$name.out.txt"
    $err = Join-Path $work "$name.err.txt"
    $argList = @("--diagnose-update") + $extra
    $p = Start-Process -FilePath $exePath -ArgumentList $argList -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    $null = $p.Handle  # 先拿住句柄，退出后才读得到 ExitCode
    if (-not $p.WaitForExit(180000)) { $p.Kill(); throw "${name} 超时" }
    $text = [IO.File]::ReadAllText($out, [Text.Encoding]::UTF8)
    Write-Host "---- ${name}（退出码 $($p.ExitCode)）"
    Write-Host $text
    return @{ Code = $p.ExitCode; Text = $text }
}

$server = $null
try {
    $server = Start-Process -FilePath $Python -ArgumentList @("-m", "http.server", "$Port", "--bind", "127.0.0.1", "--directory", "`"$web`"") `
        -NoNewWindow -PassThru -RedirectStandardOutput (Join-Path $work "http.out.txt") -RedirectStandardError (Join-Path $work "http.err.txt")
    $up = $false
    for ($i = 0; $i -lt 50 -and -not $up; $i++) {
        try {
            Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 "http://127.0.0.1:$Port/releases/latest.json" | Out-Null
            $up = $true
        } catch { Start-Sleep -Milliseconds 200 }
    }
    if (-not $up) { throw "本地 http 服务没起来（端口 ${Port}）" }

    $base = "http://127.0.0.1:$Port"

    # 0. 被测 exe 要是正式构建（旧清单只检查不下载，顺便看输出里的 release=）
    $r = Invoke-Diag $appExe "$base/releases-old/" @() "probe"
    if ($r.Text -notmatch "release=1") {
        throw "被测 exe 不是正式构建：用 LEMONSHOT_VERSION_FULL=0.1.0.1 LEMONSHOT_RELEASE_BUILD=1 scripts/build-windows.sh x86_64 构建"
    }
    Check ($r.Code -eq 2 -and $r.Text -match "result=up-to-date") "清单版本更旧 → result=up-to-date，退出码 2"

    $orig = Hash $appExe
    $new = Hash $asset
    $apply = @("--apply", "`"$appExe`"", "--no-relaunch")

    # 1. 清单验签不过：不下载、不替换
    $r = Invoke-Diag $appExe "$base/releases-badsig/" $apply "badsig"
    Check ($r.Code -eq 1 -and $r.Text -match "result=verify") "清单验签不过 → result=verify，退出码 1"
    Check ((Hash $appExe) -eq $orig) "验签不过时 exe 不变"

    # 2. 安装包 SHA-256 对不上：删掉下载的文件、不替换
    $r = Invoke-Diag $appExe "$base/releases-badsha/" $apply "badsha"
    Check ($r.Code -eq 1 -and $r.Text -match "result=verify") "安装包核对不过 → result=verify，退出码 1"
    Check ((Hash $appExe) -eq $orig) "核对不过时 exe 不变"
    Check (-not (Test-Path "$appExe.old")) "核对不过时没有 .old"
    Check (@(Get-ChildItem -Recurse -File $updates -Filter "*.part" -ErrorAction SilentlyContinue).Count -eq 0) "核对不过的 .part 已删掉"

    # 3. 连不上
    $r = Invoke-Diag $appExe "http://127.0.0.1:$($Port + 1)/releases/" @() "offline"
    Check ($r.Code -eq 1 -and $r.Text -match "result=network") "连不上 → result=network，退出码 1"

    # 4. 正常：下载、校验，替换正在运行的自己（运行中的 exe 改名为 .old + 复制新 exe）
    $r = Invoke-Diag $appExe "$base/releases/" $apply "apply"
    Check ($r.Code -eq 0 -and $r.Text -match "result=ok") "检查 → 下载 → 校验 → 替换 → result=ok，退出码 0"
    Check ((Hash $appExe) -eq $new) "exe 已换成新版本"
    Check ((Test-Path "$appExe.old") -and ((Hash "$appExe.old") -eq $orig)) "原 exe 改名为 LemonShot.exe.old"
    Check (Test-Path (Join-Path $updates "$Version\$assetName")) "安装包在 data\updates\${Version}\"
    Check ((Test-Path (Join-Path $updates "$Version\latest.json")) -and (Test-Path (Join-Path $updates "$Version\latest.json.sig"))) "清单与签名存进了版本目录"
    Check (Test-Path (Join-Path $updates "update.log")) "写了 update.log"

    # 5. 已经下好的不再下载
    $r = Invoke-Diag $appExe "$base/releases/" @() "cached"
    Check ($r.Code -eq 0 -and $r.Text -match "result=ok") "已下好的安装包直接用 → result=ok"

    # 6. 换上去的新 exe 能运行：清单版本更旧 → 已是最新
    $r = Invoke-Diag $appExe "$base/releases-old/" @() "after"
    Check ($r.Code -eq 2 -and $r.Text -match "result=up-to-date") "替换后的 exe 能运行，旧清单 → result=up-to-date，退出码 2"
} finally {
    if ($server -and -not $server.HasExited) { Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item Env:LEMONSHOT_UPDATE_BASE, Env:LEMONSHOT_UPDATE_PUBKEY -ErrorAction SilentlyContinue
    if ($Keep) { Write-Host "临时目录：${work}" } else { Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue }
}

if ($script:fail) { Write-Host "自动更新端到端测试：$($script:fail) 项失败"; exit 1 }
Write-Host "自动更新端到端测试：全部通过"
exit 0
