#!/usr/bin/env python3
"""把两端 --selftest 渲染出的真实界面 PNG 转成官网用的 WebP。

用法
  python3 scripts/import-shots.py --platform mac --lang zh-Hans <selftest 输出目录>
  python3 scripts/import-shots.py --platform win --lang en <selftest 输出目录>

  selftest 输出目录来自：
    Mac      scripts/selftest-macos.sh <目录>（--lang zh-Hans|en，--theme light|dark）
    Windows  LemonShot-x64.exe --selftest <目录> --scale 2
    CI       每次构建的产物 selftest-mac / selftest-win（gh run download <运行号> -n selftest-mac）

输出到 src/assets/shots/<platform>/<lang>/<名字>.webp，页面按名字取（缺的语言自动退回 zh-Hans）。
自测图的逻辑尺寸见 docs/spec.md 1.1（截图层 1280×800，--scale 2 时像素翻倍），下面的裁切按 2 倍像素写。
"""
import argparse
import os
import sys

from PIL import Image

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src", "assets", "shots")

# 原样导入的界面（名字 = selftest 状态名）及最大宽度
FULL = {
    "capture-selecting": 2048, "capture-selected": 2048, "capture-annotated": 2048, "record-setup": 2048,
    "longshot": 2048, "shell": 1600, "ocr": 1040, "translate": 1120, "pin": 936, "pin-library": 1440,
    "menu": 696, "toast": 442, "record-bar": 524, "record-keys": 1040, "audio": 696, "toolbar-hover": 1462,
    "update-card": 800, "update-card-available": 800,
}
for n in ("general", "capture", "annotate", "save", "pin", "color", "ocr", "record", "audio", "shortcuts",
          "permissions", "about"):
    FULL[f"prefs-{n}"] = 1520
for n in ("rect", "ellipse", "line", "arrow", "pen", "mosaic", "text", "step", "highlight", "magnify"):
    FULL[f"popover-{n}"] = 1506

# 从大图里裁出的局部：名字 → (来源, (左, 上, 右, 下) 2 倍像素)
CROPS = {
    "magnifier": ("capture-selecting", (826, 626, 1094, 1018)),
    "toolbar": ("capture-annotated", (300, 1104, 1700, 1212)),
    "capture-tips": ("capture-selecting", (22, 1458, 778, 1578)),
    "annotate-detail": ("capture-annotated", (392, 286, 1700, 1112)),
}


# 胶囊形浮层（自测图带了假背景条纹）：裁到胶囊本身，四角按高度一半做圆角透明。框为 2 倍像素
PILLS = {
    "toast": (48, 48, 394, 120),
    "record-bar": (49, 88, 474, 166),
}


def pill(im, box):
    im = im.crop(box).convert("RGBA")
    k = 4  # 超采样，圆角边缘平滑
    w, h = im.size
    mask = Image.new("L", (w * k, h * k), 0)
    from PIL import ImageDraw
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, w * k - 1, h * k - 1), radius=h * k // 2, fill=255)
    im.putalpha(mask.resize((w, h), Image.LANCZOS))
    return im


def save(im, path, max_w):
    if im.width > max_w:
        im = im.resize((max_w, round(im.height * max_w / im.width)), Image.LANCZOS)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    has_alpha = im.mode == "RGBA" and im.getextrema()[3][0] < 255
    im = im if has_alpha else im.convert("RGB")
    im.save(path, "WEBP", quality=88, method=6)
    return os.path.getsize(path)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--platform", choices=["mac", "win"], required=True)
    p.add_argument("--lang", default="zh-Hans")
    p.add_argument("src")
    a = p.parse_args()
    out = os.path.join(ROOT, a.platform, a.lang)
    total = 0
    for name, max_w in FULL.items():
        f = os.path.join(a.src, name + ".png")
        if not os.path.exists(f):
            continue
        im = Image.open(f).convert("RGBA")
        if name in PILLS:
            box = PILLS[name]
            if im.width != 442 and name == "toast" or im.width != 524 and name == "record-bar":
                k = im.width / (442 if name == "toast" else 524)
                box = tuple(round(v * k) for v in box)
            im = pill(im, box)
        total += save(im, os.path.join(out, name + ".webp"), max_w)
    for name, (src, box) in CROPS.items():
        f = os.path.join(a.src, src + ".png")
        if not os.path.exists(f):
            continue
        im = Image.open(f).convert("RGBA")
        if im.width != 2560:  # 不是 --scale 2 的输出，按比例换算裁切框
            k = im.width / 2560
            box = tuple(round(v * k) for v in box)
        total += save(im.crop(box), os.path.join(out, name + ".webp"), 2048)
    print(f"{a.platform}/{a.lang}: {total / 1024:.0f} KB -> {os.path.relpath(out)}")


if __name__ == "__main__":
    sys.exit(main())
