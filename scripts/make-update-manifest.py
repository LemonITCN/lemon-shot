#!/usr/bin/env python3
"""生成并签名自动更新清单 latest.json（docs/update.md 2），CI 发版时调用，产物挂到 GitHub Release 上。
官网服务器（lemon-product-portal 仓库的启动器）从 Release 拉安装包和这份清单，验签后对外提供。
只用 Python 标准库 + openssl 3。

用法
  make-update-manifest.py --version 0.1.0.14 --tag v0.1.0.14 --commit <sha> --notes notes-zh.txt [--notes-en notes-en.txt] \\
      --asset macos=out/LemonShot-0.1.0.14-macOS.zip --asset macos-dmg=out/...dmg --asset windows-x64=out/...exe ... \\
      --out out/latest.json        # 同时写 out/latest.json.sig

环境变量
  UPDATE_SIGNING_KEY   Ed25519 私钥种子（32 字节 base64，仓库 Secrets）
"""
import argparse
import base64
import datetime
import hashlib
import json
import os
import re
import subprocess
import tempfile
import urllib.parse
import urllib.request

PRODUCT = "LemonShot"
UA = f"{PRODUCT}-release/1"


def log(*a):
    print(*a, flush=True)


# ------------------------------------------------------------------ 签名（Ed25519，openssl 3）

def ed25519_sign(data):
    seed = base64.b64decode(os.environ["UPDATE_SIGNING_KEY"].strip())
    if len(seed) != 32:
        raise SystemExit("UPDATE_SIGNING_KEY 不是 32 字节的 Ed25519 种子")
    der = bytes.fromhex("302e020100300506032b657004220420") + seed  # PKCS#8 包装
    with tempfile.TemporaryDirectory() as d:
        kp, mp = os.path.join(d, "k.der"), os.path.join(d, "m.bin")
        open(kp, "wb").write(der)
        os.chmod(kp, 0o600)
        open(mp, "wb").write(data)
        sig = subprocess.run(["openssl", "pkeyutl", "-sign", "-rawin", "-keyform", "DER", "-inkey", kp, "-in", mp],
                             check=True, capture_output=True).stdout
    if len(sig) != 64:
        raise SystemExit("openssl 签名长度不对")
    return base64.b64encode(sig).decode()


# ------------------------------------------------------------------ 英文更新说明
# 微软免密钥接口 → 谷歌免费接口；都失败时用中文原文。
# 官网（lemon-product-portal 仓库）展示更新记录时，产品目录里 changelog.en.json 的人工译文优先于这里的机器翻译。

_ms_token = None


def _ms_translate(chunk):
    global _ms_token
    if _ms_token is None:
        req = urllib.request.Request("https://edge.microsoft.com/translate/auth", headers={"User-Agent": UA})
        with urllib.request.urlopen(req, timeout=20) as r:
            _ms_token = r.read().decode().strip()
    body = json.dumps([{"Text": t} for t in chunk]).encode()
    req = urllib.request.Request(
        "https://api-edge.cognitivetranslator.com/translate?api-version=3.0&from=zh-Hans&to=en", data=body,
        method="POST", headers={"Authorization": f"Bearer {_ms_token}", "Content-Type": "application/json",
                                "User-Agent": UA})
    with urllib.request.urlopen(req, timeout=30) as r:
        return [item["translations"][0]["text"].strip() for item in json.loads(r.read())]


def _google_translate(chunk):
    out = []
    for t in chunk:
        url = ("https://translate.googleapis.com/translate_a/single?client=gtx&sl=zh-CN&tl=en&dt=t&q="
               + urllib.parse.quote(t))
        with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=20) as r:
            data = json.loads(r.read())
        out.append("".join(seg[0] for seg in data[0] if seg and seg[0]).strip())
    return out


def translate_lines(lines, cache):
    """中文 → 英文。返回与 lines 等长的列表；翻不了的行保留中文原文。"""
    todo = [l for l in dict.fromkeys(lines) if l not in cache and re.search(r"[\u4e00-\u9fff]", l)]
    for i in range(0, len(todo), 25):
        chunk = todo[i:i + 25]
        for name, fn in (("微软", _ms_translate), ("谷歌", _google_translate)):
            try:
                for src, en in zip(chunk, fn(chunk)):
                    if en:
                        cache[src] = en
                break
            except Exception as e:
                log(f"  警告：{name}翻译失败：{e}")
    return [cache.get(l) or l for l in lines]


def file_info(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return {"name": os.path.basename(path), "size": os.path.getsize(path), "sha256": h.hexdigest()}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--version", required=True)
    p.add_argument("--tag", required=True)
    p.add_argument("--commit", default="")
    p.add_argument("--published", default="")
    p.add_argument("--notes", required=True)
    p.add_argument("--notes-en", default="", help="人工写的英文说明（与中文同样条数），不给就机器翻译")
    p.add_argument("--asset", action="append", default=[])
    p.add_argument("--out", required=True)
    a = p.parse_args()
    notes = [l.strip() for l in open(a.notes, encoding="utf-8").read().splitlines()]
    notes = [re.sub(r"^[-*]\s+", "", l) for l in notes if l and not l.startswith("#")]
    english = []
    if a.notes_en:
        english = [l.strip() for l in open(a.notes_en, encoding="utf-8").read().splitlines() if l.strip()]
    if len(english) != len(notes):
        english = translate_lines(notes, {})
    assets = {}
    for spec in a.asset:
        key, path = spec.split("=", 1)
        assets[key] = file_info(path)
    manifest = {
        "schema": 1, "product": PRODUCT, "version": a.version, "tag": a.tag, "commit": a.commit,
        "publishedAt": a.published or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "notes": {"zh-Hans": notes, "en": english},
        "assets": assets,
    }
    body = json.dumps(manifest, ensure_ascii=False, separators=(",", ":")).encode()
    open(a.out, "wb").write(body)
    open(a.out + ".sig", "w").write(ed25519_sign(body))
    log(f"更新清单 {a.version}：{len(assets)} 个安装包，{len(notes)} 条说明 → {a.out}(.sig)")


if __name__ == "__main__":
    main()
