#!/usr/bin/env python3
"""自动更新端到端测试的辅助工具（Mac 用；Windows 的 scripts/test-update-windows.ps1 内嵌同一份）。
纯 Python 的 Ed25519 签名（RFC 8032 参考实现，只用标准库）+ 生成测试用的发布目录。

  update-test-tool.py selftest
  update-test-tool.py make <web 根目录> <新版本> <安装包> <安装包文件名> <资产键>
      生成 releases/（正常）、releases-badsig/（换钥匙签）、releases-badsha/（SHA-256 不对）、releases-old/（版本 0.0.0.1），
      标准输出打印测试公钥（base64）
"""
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


def write_release(root, base, version, asset_src, asset_name, key, seed, sha_override=None):
    d = os.path.join(root, base)
    os.makedirs(os.path.join(d, version), exist_ok=True)
    shutil.copyfile(asset_src, os.path.join(d, version, asset_name))
    data = open(asset_src, "rb").read()
    entry = {"name": asset_name, "size": len(data), "sha256": sha_override or hashlib.sha256(data).hexdigest()}
    manifest = {
        "schema": 1, "product": "LemonShot", "version": version, "tag": "v" + version, "commit": "test",
        "publishedAt": "2026-12-01T00:00:00Z",
        "notes": {"zh-Hans": ["测试说明一", "测试说明二"], "en": ["Test note one", "Test note two"]},
        "assets": {key: entry},
    }
    body = json.dumps(manifest, ensure_ascii=False, indent=2).encode("utf-8")
    open(os.path.join(d, "latest.json"), "wb").write(body)
    open(os.path.join(d, "latest.json.sig"), "w").write(b64(sign(seed, body)))
    return body


def main():
    cmd = sys.argv[1]
    if cmd == "selftest":
        s1 = bytes.fromhex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
        assert public_key(s1).hex() == "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
        assert sign(s1, b"").hex().startswith("e5564300c360ac729086e2cc806e828a")
        print("ed25519 ok")
        return
    if cmd == "make":
        root, version, asset, name, key = sys.argv[2:7]
        seed, other = os.urandom(32), os.urandom(32)
        write_release(root, "releases", version, asset, name, key, seed)
        body = write_release(root, "releases-badsig", version, asset, name, key, seed)
        open(os.path.join(root, "releases-badsig", "latest.json.sig"), "w").write(b64(sign(other, body)))
        write_release(root, "releases-badsha", version, asset, name, key, seed, sha_override="0" * 64)
        write_release(root, "releases-old", "0.0.0.1", asset, name, key, seed)
        print(b64(public_key(seed)))
        return
    sys.exit("unknown command")


if __name__ == "__main__":
    main()
