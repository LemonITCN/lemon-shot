#!/usr/bin/env python3
"""把 Release 和官网推到腾讯云 COS（经 CDN 对外），只用 Python 标准库 + openssl 命令行。

用法
  publish-cos.py release --version 0.1.0.14 --tag v0.1.0.14 --commit <sha> --notes notes-zh.txt \
      --asset macos=out/LemonShot-0.1.0.14-macOS.zip --asset macos-dmg=out/...dmg --asset windows-x64=out/...exe ...
      [--out-manifest dist/latest.json]
  publish-cos.py site --dir website/dist
  publish-cos.py backfill            # 用 GitHub Releases 历史重建 releases/index.json（首次或丢失时）

环境变量
  TENCENTCLOUD_SECRET_ID / TENCENTCLOUD_SECRET_KEY   腾讯云子账号密钥（仓库 Secrets）
  UPDATE_SIGNING_KEY       Ed25519 私钥种子（32 字节 base64，仓库 Secrets），release 用
  COS_BUCKET               默认 lemon-shot-portal-1255447022
  COS_REGION               默认 ap-beijing
  COS_DOMAIN               默认 myqcloud.com（本机网络连不上时可用 tencentcos.cn）
  SITE_HOST                对外域名，默认 lemon-shot.lemonit.cn（刷新 CDN 用）
  GITHUB_REPOSITORY / GH_TOKEN   backfill 读 GitHub Releases 用

约定见 docs/update.md 第 2 节。其他产品复制本脚本时改 PRODUCT 与上面几个默认值即可。
"""
import argparse
import base64
import datetime
import hashlib
import hmac
import json
import mimetypes
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

PRODUCT = "LemonShot"
BUCKET = os.environ.get("COS_BUCKET", "lemon-shot-portal-1255447022")
REGION = os.environ.get("COS_REGION", "ap-beijing")
COS_DOMAIN = os.environ.get("COS_DOMAIN", "myqcloud.com")
SITE_HOST = os.environ.get("SITE_HOST", "lemon-shot.lemonit.cn")
PREFIX = "releases/"
NO_CACHE = "no-cache, max-age=0"
IMMUTABLE = "public, max-age=31536000, immutable"
UA = f"{PRODUCT}-publisher/1"


def log(*a):
    print(*a, flush=True)


# ------------------------------------------------------------------ COS（XML API，V5 签名）

def _cos_sign(method, path, params, headers, sid, skey):
    now = int(time.time())
    kt = f"{now - 60};{now + 3600}"
    sign_key = hmac.new(skey.encode(), kt.encode(), hashlib.sha1).hexdigest()
    q = lambda v: urllib.parse.quote(str(v), safe="-_.~")
    lp = sorted((k.lower(), q(v)) for k, v in params.items())
    lh = sorted((k.lower(), q(v)) for k, v in headers.items())
    fmt = f"{method.lower()}\n{path}\n{'&'.join(f'{k}={v}' for k, v in lp)}\n{'&'.join(f'{k}={v}' for k, v in lh)}\n"
    sts = f"sha1\n{kt}\n{hashlib.sha1(fmt.encode()).hexdigest()}\n"
    sig = hmac.new(sign_key.encode(), sts.encode(), hashlib.sha1).hexdigest()
    return (f"q-sign-algorithm=sha1&q-ak={sid}&q-sign-time={kt}&q-key-time={kt}"
            f"&q-header-list={';'.join(k for k, _ in lh)}&q-url-param-list={';'.join(k for k, _ in lp)}"
            f"&q-signature={sig}")


def cos(method, key, body=None, params=None, headers=None, ok404=False, tries=4):
    sid = os.environ["TENCENTCLOUD_SECRET_ID"]
    skey = os.environ["TENCENTCLOUD_SECRET_KEY"]
    host = f"{BUCKET}.cos.{REGION}.{COS_DOMAIN}"
    path = "/" + key.lstrip("/")
    params = params or {}
    signed = {"Host": host}
    extra = dict(headers or {})
    if body is not None:
        signed["Content-Length"] = str(len(body))
        signed["Content-MD5"] = base64.b64encode(hashlib.md5(body).digest()).decode()
    url = f"https://{host}{urllib.parse.quote(path)}"
    if params:
        url += "?" + "&".join(k if v == "" else f"{k}={urllib.parse.quote(str(v), safe='')}" for k, v in params.items())
    last = None
    for attempt in range(tries):
        hdrs = dict(signed)
        hdrs.update(extra)
        hdrs["Authorization"] = _cos_sign(method, path, params, signed, sid, skey)
        hdrs["User-Agent"] = UA
        req = urllib.request.Request(url, data=body, method=method, headers=hdrs)
        try:
            with urllib.request.urlopen(req, timeout=300) as r:
                return r.status, r.read()
        except urllib.error.HTTPError as e:
            data = e.read()
            if e.code == 404 and ok404:
                return 404, data
            last = f"HTTP {e.code} {data[:400]!r}"
            if e.code < 500 and e.code != 429:
                break
        except Exception as e:  # 网络抖动重试
            last = repr(e)
        time.sleep(2 * (attempt + 1))
    raise RuntimeError(f"COS {method} {key} 失败：{last}")


def cos_put(key, data, content_type=None, cache=NO_CACHE):
    ct = content_type or mimetypes.guess_type(key)[0] or "application/octet-stream"
    if ct.startswith("text/") or ct in ("application/json", "application/javascript", "image/svg+xml"):
        ct += "; charset=utf-8"
    cos("PUT", key, body=data, headers={"Content-Type": ct, "Cache-Control": cache})
    log(f"  上传 {key}（{len(data)} 字节，{cache.split(',')[0]}）")


def cos_get(key):
    status, data = cos("GET", key, ok404=True)
    return None if status == 404 else data


def cos_ensure_website():
    """桶开静态网站：目录访问自动补 index.html，找不到时给 404.html。"""
    xml = (b"<WebsiteConfiguration><IndexDocument><Suffix>index.html</Suffix></IndexDocument>"
           b"<ErrorDocument><Key>404.html</Key></ErrorDocument></WebsiteConfiguration>")
    try:
        cos("PUT", "", body=xml, params={"website": ""}, headers={"Content-Type": "application/xml"})
        log("  桶静态网站：index.html / 404.html")
    except RuntimeError as e:
        log(f"  警告：没能设置桶的静态网站（子账号可能没有 PutBucketWebsite 权限）：{e}")


# ------------------------------------------------------------------ CDN 刷新（API 3.0，TC3-HMAC-SHA256）

def tc3(service, action, version, payload, region=""):
    sid = os.environ["TENCENTCLOUD_SECRET_ID"]
    skey = os.environ["TENCENTCLOUD_SECRET_KEY"]
    host = f"{service}.tencentcloudapi.com"
    ts = int(time.time())
    date = datetime.datetime.fromtimestamp(ts, datetime.timezone.utc).strftime("%Y-%m-%d")
    body = json.dumps(payload).encode()
    canon = ("POST\n/\n\ncontent-type:application/json; charset=utf-8\nhost:" + host + "\n\n"
             "content-type;host\n" + hashlib.sha256(body).hexdigest())
    scope = f"{date}/{service}/tc3_request"
    sts = f"TC3-HMAC-SHA256\n{ts}\n{scope}\n{hashlib.sha256(canon.encode()).hexdigest()}"
    k = hmac.new(("TC3" + skey).encode(), date.encode(), hashlib.sha256).digest()
    k = hmac.new(k, service.encode(), hashlib.sha256).digest()
    k = hmac.new(k, b"tc3_request", hashlib.sha256).digest()
    sig = hmac.new(k, sts.encode(), hashlib.sha256).hexdigest()
    hdrs = {
        "Authorization": f"TC3-HMAC-SHA256 Credential={sid}/{scope}, SignedHeaders=content-type;host, Signature={sig}",
        "Content-Type": "application/json; charset=utf-8", "Host": host, "X-TC-Action": action,
        "X-TC-Timestamp": str(ts), "X-TC-Version": version, "User-Agent": UA,
    }
    if region:
        hdrs["X-TC-Region"] = region
    req = urllib.request.Request(f"https://{host}/", data=body, method="POST", headers=hdrs)
    with urllib.request.urlopen(req, timeout=30) as r:
        resp = json.loads(r.read())["Response"]
    if "Error" in resp:
        raise RuntimeError(f"{resp['Error'].get('Code')}: {resp['Error'].get('Message')}")
    return resp


def purge(urls=None, paths=None):
    """刷新 CDN 缓存；子账号没有 CDN 权限时只警告（清单本身是 no-cache，CDN 遵循源站缓存头时也会很快更新）。"""
    try:
        if urls:
            tc3("cdn", "PurgeUrlsCache", "2018-06-06", {"Urls": urls})
            log(f"  刷新 CDN：{len(urls)} 个地址")
        if paths:
            tc3("cdn", "PurgePathCache", "2018-06-06", {"Paths": paths, "FlushType": "flush"})
            log(f"  刷新 CDN 目录：{', '.join(paths)}")
    except Exception as e:
        log(f"  警告：CDN 刷新失败（给子账号加 cdn:PurgeUrlsCache / cdn:PurgePathCache 权限即可）：{e}")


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
# 顺序：仓库里人工校对的译文（website/changelog.en.json）→ 缓存（COS releases/i18n-cache.json）→ 微软免密钥接口 → 谷歌免费接口。
# 都失败时用中文原文，不写缓存，下次发布再补翻。

OVERRIDES_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "website", "changelog.en.json")
_ms_token = None


def _overrides():
    try:
        return {k: v for k, v in json.load(open(OVERRIDES_FILE, encoding="utf-8")).items() if not k.startswith("_")}
    except (OSError, ValueError):
        return {}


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
    fixed = _overrides()
    todo = [l for l in dict.fromkeys(lines) if l not in fixed and l not in cache and re.search(r"[\u4e00-\u9fff]", l)]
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
    return [fixed.get(l) or cache.get(l) or l for l in lines]


def retranslate(entries, cache):
    """历史条目里英文还是中文原文的（当时翻译失败），这次补上。"""
    for e in entries:
        zh = e.get("notes", {}).get("zh-Hans", [])
        if zh:
            e.setdefault("notes", {})["en"] = translate_lines(zh, cache)


def load_json(key, default):
    raw = cos_get(key)
    if raw is None:
        return default
    try:
        return json.loads(raw)
    except ValueError:
        return default


def dump(obj):
    return json.dumps(obj, ensure_ascii=False, indent=1).encode()


# ------------------------------------------------------------------ 命令

def file_info(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return {"name": os.path.basename(path), "size": os.path.getsize(path), "sha256": h.hexdigest()}


def cmd_release(a):
    notes = [l.strip() for l in open(a.notes, encoding="utf-8").read().splitlines()]
    notes = [re.sub(r"^[-*]\s+", "", l) for l in notes if l and not l.startswith("#")]
    cache = load_json(PREFIX + "i18n-cache.json", {})
    assets, paths = {}, {}
    for spec in a.asset:
        key, path = spec.split("=", 1)
        assets[key] = file_info(path)
        paths[key] = path
    manifest = {
        "schema": 1, "product": PRODUCT, "version": a.version, "tag": a.tag, "commit": a.commit,
        "publishedAt": a.published or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "notes": {"zh-Hans": notes, "en": translate_lines(notes, cache)},
        "assets": assets,
    }
    body = json.dumps(manifest, ensure_ascii=False, separators=(",", ":")).encode()
    sig = ed25519_sign(body).encode()
    if a.out_manifest:  # 同一份清单也挂到 GitHub Release（备用来源）
        open(a.out_manifest, "wb").write(body)
        open(a.out_manifest + ".sig", "wb").write(sig)
    log(f"发布 {PRODUCT} {a.version} 到 COS {BUCKET}")
    for key, path in paths.items():  # 先传安装包，最后传清单：客户端看到新清单时文件一定已经在了
        cos_put(f"{PREFIX}{a.version}/{assets[key]['name']}", open(path, "rb").read(), cache=IMMUTABLE)
    index = load_json(PREFIX + "index.json", None)
    if index is None:
        index = build_index_from_github()
    entries = [e for e in index.get("releases", []) if e.get("version") != a.version]
    retranslate(entries, cache)
    entries.insert(0, manifest)
    entries.sort(key=lambda e: [int(x) for x in re.findall(r"\d+", e.get("version", "0"))], reverse=True)
    index = {"schema": 1, "product": PRODUCT, "latest": a.version, "releases": entries}
    cos_put(PREFIX + "i18n-cache.json", dump(cache))
    cos_put(PREFIX + "index.json", dump(index))
    cos_put(PREFIX + "latest.json.sig", sig, content_type="text/plain")
    cos_put(PREFIX + "latest.json", body, content_type="application/json")
    purge(urls=[f"https://{SITE_HOST}/{PREFIX}{n}" for n in ("latest.json", "latest.json.sig", "index.json")] +
               [f"http://{SITE_HOST}/{PREFIX}{n}" for n in ("latest.json", "latest.json.sig")])


def build_index_from_github():
    """从 GitHub Releases 重建历史（不含 COS 上的安装包：老版本的下载地址直接指向 GitHub）。"""
    repo = os.environ.get("GITHUB_REPOSITORY", "LemonITCN/lemon-shot")
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    out, page = [], 1
    cache = load_json(PREFIX + "i18n-cache.json", {})
    keymap = [("macOS.zip", "macos"), ("macOS.dmg", "macos-dmg"), ("Windows-x64.exe", "windows-x64"),
              ("Windows-x86.exe", "windows-x86"), ("Windows-ARM64.exe", "windows-arm64")]
    while True:
        req = urllib.request.Request(f"https://api.github.com/repos/{repo}/releases?per_page=100&page={page}",
                                     headers={"User-Agent": UA, "Accept": "application/vnd.github+json",
                                              **({"Authorization": f"Bearer {token}"} if token else {})})
        with urllib.request.urlopen(req, timeout=30) as r:
            rels = json.loads(r.read())
        if not rels:
            break
        for rel in rels:
            if rel.get("draft") or rel.get("prerelease"):
                continue
            body = rel.get("body") or ""
            sec = body.split("## 更新内容", 1)[1] if "## 更新内容" in body else ""
            lines = [l[2:].strip() for l in sec.splitlines() if l.startswith("- ")]
            assets = {}
            for asset in rel.get("assets", []):
                for suffix, key in keymap:
                    if asset["name"].endswith(suffix):
                        d = (asset.get("digest") or "").replace("sha256:", "")
                        assets[key] = {"name": asset["name"], "size": asset["size"], "sha256": d,
                                       "url": asset["browser_download_url"]}
            tag = rel["tag_name"]
            out.append({"schema": 1, "product": PRODUCT, "version": tag.lstrip("v"), "tag": tag,
                        "commit": rel.get("target_commitish", ""), "publishedAt": rel.get("published_at", ""),
                        "notes": {"zh-Hans": lines, "en": translate_lines(lines, cache)}, "assets": assets})
        page += 1
    cos_put(PREFIX + "i18n-cache.json", dump(cache))
    log(f"  从 GitHub Releases 取到 {len(out)} 个历史版本")
    return {"schema": 1, "product": PRODUCT, "releases": out}


def cmd_backfill(a):
    old = load_json(PREFIX + "index.json", {"releases": []})
    hist = build_index_from_github()
    have = {e["version"] for e in old.get("releases", [])}
    entries = old.get("releases", []) + [e for e in hist["releases"] if e["version"] not in have]
    cache = load_json(PREFIX + "i18n-cache.json", {})
    retranslate(entries, cache)
    cos_put(PREFIX + "i18n-cache.json", dump(cache))
    entries.sort(key=lambda e: [int(x) for x in re.findall(r"\d+", e.get("version", "0"))], reverse=True)
    latest = old.get("latest") or (entries[0]["version"] if entries else "")
    cos_put(PREFIX + "index.json", dump({"schema": 1, "product": PRODUCT, "latest": latest, "releases": entries}))
    purge(urls=[f"https://{SITE_HOST}/{PREFIX}index.json"])


def cmd_site(a):
    root = os.path.abspath(a.dir)
    log(f"发布官网 {root} 到 COS {BUCKET}")
    cos_ensure_website()
    files = []
    for d, _, names in os.walk(root):
        for n in names:
            files.append(os.path.relpath(os.path.join(d, n), root).replace(os.sep, "/"))
    # 带内容哈希的静态资源先传，页面最后传：页面一换，引用的资源一定已经在了
    files.sort(key=lambda p: (p.endswith(".html"), p))
    for rel in files:
        if rel.startswith(PREFIX):
            continue  # 不碰发布目录
        if rel.startswith("_astro/") or rel.startswith("assets/"):
            cache = IMMUTABLE
        elif rel.endswith(".html") or rel.endswith(".xml") or rel.endswith(".txt") or rel.endswith(".webmanifest"):
            cache = NO_CACHE
        else:
            cache = "public, max-age=86400"
        cos_put(rel, open(os.path.join(root, rel), "rb").read(), cache=cache)
    purge(paths=[f"https://{SITE_HOST}/"])


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("release")
    r.add_argument("--version", required=True)
    r.add_argument("--tag", required=True)
    r.add_argument("--commit", default="")
    r.add_argument("--published", default="")
    r.add_argument("--notes", required=True)
    r.add_argument("--asset", action="append", default=[])
    r.add_argument("--out-manifest", default="")
    s = sub.add_parser("site")
    s.add_argument("--dir", required=True)
    sub.add_parser("backfill")
    a = p.parse_args()
    {"release": cmd_release, "site": cmd_site, "backfill": cmd_backfill}[a.cmd](a)


if __name__ == "__main__":
    main()
