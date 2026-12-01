#!/bin/bash
# 自动更新端到端测试（Mac，docs/update.md 7、docs/testing.md「Mac 自动更新端到端」）。
# 用法：scripts/test-update-macos.sh <旧版本 LemonShot.app> <新版本 zip>
#   旧版本：正式构建（LEMONSHOT_RELEASE_BUILD=1），版本号小于新版本
#   新版本 zip：ditto -c -k --keepParent 打的 LemonShot.app，与旧版本同一张证书签名（签名要求一致）
# 在临时目录（.noindex）的 App 副本上测，不碰 /Applications；本地 python3 -m http.server 当更新源，测试密钥随机生成。
# 用例：验签不过、安装包 SHA-256 不对、已是最新、正常下载 + 核对 + 替换（核对版本号与签名要求）。退出码 0 全部通过。
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OLD_APP="$1"
NEW_ZIP="$2"
PORT="${PORT:-8765}"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lemonshot-update-e2e.XXXXXX")"
APPDIR="$WORK/app.noindex"
WEB="$WORK/web"
mkdir -p "$APPDIR" "$WEB"
APP="$APPDIR/LemonShot.app"
ditto "$OLD_APP" "$APP"
BIN="$APP/Contents/MacOS/LemonShot"
NEW_VER="$(unzip -p "$NEW_ZIP" LemonShot.app/Contents/Info.plist | plutil -extract CFBundleShortVersionString raw -)"
OLD_VER="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
OLD_DR="$(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')"
echo "旧版本 $OLD_VER → 新版本 $NEW_VER"
FAIL=0
pass() { echo "通过：$1"; }
fail() { echo "失败：$1"; FAIL=1; }

python3 -I "$ROOT/scripts/update-test-tool.py" selftest || exit 1
PUB="$(python3 -I "$ROOT/scripts/update-test-tool.py" make "$WEB" "$NEW_VER" "$NEW_ZIP" "LemonShot-$NEW_VER-macOS.zip" macos)" || exit 1
(cd "$WEB" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >"$WORK/http.log" 2>&1) &
HTTP=$!
cleanup() {
  kill "$HTTP" 2>/dev/null
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1
  [ "${KEEP:-0}" = 1 ] || rm -rf "$WORK"
}
trap cleanup EXIT
for i in $(seq 1 50); do curl -fs "http://127.0.0.1:$PORT/releases/latest.json" >/dev/null && break; sleep 0.2; done

export LEMONSHOT_UPDATE_PUBKEY="$PUB"
run() { # run <发布目录> <更新目录> [参数...] → 退出码
  local base="$1" dir="$2"
  shift 2
  LEMONSHOT_UPDATE_BASE="http://127.0.0.1:$PORT/$base/" LEMONSHOT_UPDATE_DIR="$dir" "$BIN" --diagnose-update "$@" >"$WORK/out.txt" 2>&1
  local rc=$?
  sed 's/^/    /' "$WORK/out.txt"
  return $rc
}

run releases-badsig "$WORK/u1.noindex"; rc=$?
[ $rc = 1 ] && pass "清单验签不过 → 1" || fail "清单验签不过应退出 1，实际 $rc"
run releases-badsha "$WORK/u2.noindex"; rc=$?
[ $rc = 1 ] && pass "安装包 SHA-256 不对 → 1" || fail "SHA-256 不对应退出 1，实际 $rc"
if find "$WORK/u2.noindex" -name '*.part' 2>/dev/null | grep -q .; then fail "核对不过的 .part 没删"; fi
run releases-old "$WORK/u3.noindex"; rc=$?
[ $rc = 2 ] && pass "清单比自己旧 → 已是最新 2" || fail "已是最新应退出 2，实际 $rc"
run releases "$WORK/u4.noindex" --apply "$APP" --no-relaunch; rc=$?
[ $rc = 0 ] && pass "下载、核对、交给替换脚本 → 0" || fail "正常更新应退出 0，实际 $rc"
# 替换脚本等本进程退出后才动手：最多等 40 秒
GOT=""
for i in $(seq 1 80); do
  GOT="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist" 2>/dev/null || true)"
  [ "$GOT" = "$NEW_VER" ] && break
  sleep 0.5
done
[ "$GOT" = "$NEW_VER" ] && pass "App 已换成 $NEW_VER" || { fail "App 版本应为 ${NEW_VER}，实际 $GOT"; cat "$WORK/u4.noindex/update.log" 2>/dev/null | tail -30; }
codesign --verify --deep --strict "$APP" && pass "新 App 签名完好" || fail "新 App 签名校验失败"
NEW_DR="$(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')"
[ "$NEW_DR" = "$OLD_DR" ] && pass "签名要求不变（系统授权保留）" || fail "签名要求变了：$NEW_DR"
xattr -p com.apple.quarantine "$APP" >/dev/null 2>&1 && fail "新 App 带隔离属性" || pass "新 App 没有隔离属性"
# 换上去的 App 能正常启动运行（CI 的「新版本」只改了 Info.plist 版本号，二进制里的版本号还是旧的，所以拿更旧的清单查）
run releases-old "$WORK/u5.noindex"; rc=$?
[ $rc = 2 ] && pass "换上去的 App 能正常运行 → 2" || fail "换上去的 App 再查应退出 2，实际 $rc"

[ $FAIL = 0 ] && echo "自动更新端到端：全部通过" || echo "自动更新端到端：有失败"
exit $FAIL
