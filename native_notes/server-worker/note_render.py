#!/usr/bin/env python3
"""ノートの係(note-worker)の、絵を扱う助手。

使い方: note_render.py 頼み.json 答え.json   (係が呼ぶ。人が使うことは無い)

- render   ページの絵(紙 → 貼った画像 → 手書き・蛍光ペン → 文字 → 付箋)を JPEG にする
- import   貼る画像の取り込み(向きを直し、長い辺を縮めて、置き場所に書く)
- template 用紙(横罫・方眼など)の絵を作る

ノートのデータは受け取って描くだけで、書き換えない。要るもの: Pillow、numpy、PDF の背景には pdftoppm(poppler)、
日本語の字には Noto Sans CJK か IPA フォント。
"""

from __future__ import annotations

import json
import math
import os
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFont, ImageOps

Image.MAX_IMAGE_PIXELS = 120_000_000
MAX_SIDE = 1568
MAX_SCALE = 4.0
MAX_BYTES = 1_000_000
SS = 2  # 2倍で描いてから縮める(線のふちをなめらかにする)


def argb(value) -> tuple[int, int, int, int]:
    v = int(value) & 0xFFFFFFFF
    return (v >> 16) & 255, (v >> 8) & 255, v & 255, (v >> 24) & 255


# ---------------------------------------------------------------- 字

_FONT_FILES: dict[bool, tuple[str, int, bool]] = {}


def font_file(bold: bool) -> tuple[str, int, bool]:
    """(ファイル, 番号, 太字を自分で作るか)"""
    if bold in _FONT_FILES:
        return _FONT_FILES[bold]
    found = None
    for family in ("Noto Sans CJK JP", "Noto Sans JP", "IPAPGothic", "IPAGothic", "TakaoPGothic", "sans-serif:lang=ja"):
        try:
            out = subprocess.run(["fc-match", "-f", "%{file}\t%{index}\t%{family}\t%{style}", f"{family}:{'bold' if bold else 'regular'}"],
                                 capture_output=True, text=True, timeout=10).stdout.split("\t")
        except (OSError, subprocess.TimeoutExpired):
            break
        if len(out) < 4 or not os.path.exists(out[0]):
            continue
        if family.split(":")[0].replace(" ", "").lower() in out[2].replace(" ", "").lower() or family.startswith("sans-serif"):
            found = (out[0], int(out[1] or 0) & 0xFFFF, bold and "bold" not in out[3].lower())
            break
    _FONT_FILES[bold] = found or ("", 0, bold)
    return _FONT_FILES[bold]


def font(size: float, bold: bool):
    path, index, fake = font_file(bold)
    px = max(4, round(size))
    if not path:
        return ImageFont.load_default(px), fake
    return ImageFont.truetype(path, px, index=index), fake


def is_wide(ch: str) -> bool:
    return ord(ch) >= 0x2E80


def wrap(text: str, face, width: float) -> list[str]:
    """箱の幅で折り返す(日本語は1文字ずつ、英語は語ごと)。"""
    lines = []
    for raw in text.replace("\r\n", "\n").split("\n"):
        tokens, word = [], ""
        for ch in raw:
            if is_wide(ch) or ch == " ":
                if word:
                    tokens.append(word)
                    word = ""
                tokens.append(ch)
            else:
                word += ch
        if word:
            tokens.append(word)
        line = ""
        for token in tokens:
            if not line or face.getlength(line + token) <= width:
                line += token
                continue
            lines.append(line.rstrip())
            line = token.lstrip() if token == " " else token
        while face.getlength(line) > width and len(line) > 1:  # 1語が箱より長い
            n = max(1, int(len(line) * width / face.getlength(line)))
            lines.append(line[:n])
            line = line[n:]
        lines.append(line)
    return lines


def text_layer(note: dict, k: float, folded: dict | None) -> Image.Image:
    _, _, w, h = note["rect"]
    size = (max(1, round(w * k)), max(1, round(h * k)))
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    fs = float(note.get("fs", 24)) * k
    pad = fs * 0.15
    style = int(note.get("bs", 0))
    box = argb(note.get("bc", 0xFFFFF59D))
    if style == 1 or folded:
        draw.rounded_rectangle((0, 0, size[0] - 1, size[1] - 1), radius=fs * 0.2, fill=box)
    top = pad
    if folded:
        face, fake = font(fs, True)
        draw.text((pad, pad), folded.get("title", ""), font=face, fill=argb(note.get("color", 0xFF202124)), stroke_width=1 if fake else 0)
        top = float(folded.get("header", 0)) * k + pad / 2
    if not (folded and folded.get("folded")):
        bold = bool(note.get("b"))
        face, fake = font(fs, bold)
        color = argb(note.get("color", 0xFF202124))
        line_height = fs * 1.25
        ascent, descent = face.getmetrics()
        inner = max(1.0, size[0] - pad * 2)
        y = top
        for line in wrap(str(note.get("text", "")), face, inner):
            length = face.getlength(line)
            x = pad + {1: (inner - length) / 2, 2: inner - length}.get(int(note.get("al", 0)), 0)
            base = y + (line_height - (ascent + descent)) / 2
            draw.text((x, base), line, font=face, fill=color, stroke_width=max(1, round(fs * 0.02)) if fake else 0)
            thick = max(1, round(fs * 0.06))
            if note.get("u"):
                draw.line((x, base + ascent + thick, x + length, base + ascent + thick), fill=color, width=thick)
            if note.get("st"):
                draw.line((x, base + ascent * 0.66, x + length, base + ascent * 0.66), fill=color, width=thick)
            y += line_height
    if style == 2:
        draw.rounded_rectangle((0, 0, size[0] - 1, size[1] - 1), radius=fs * 0.2, outline=box, width=max(1, round(fs * 0.06)))
    return layer


# ---------------------------------------------------------------- 手書き

def spline(points: np.ndarray, values: np.ndarray, step: float) -> tuple[np.ndarray, np.ndarray]:
    """PencilKit と同じ、点を制御点とする一様3次Bスプラインの上の点(両端は端の点を通る)。"""
    n = len(points)
    if n < 2:
        return points, values
    data = np.column_stack([points, values])
    data = np.vstack([data[:1], data[:1], data, data[-1:], data[-1:]])
    gaps = np.hypot(*(np.diff(data[:, :2], axis=0).T))
    out = [data[:1]]
    for i in range(len(data) - 3):
        p = data[i:i + 4]
        m = int(min(12, max(1, math.ceil(gaps[i + 1] / step))))
        t = (np.arange(1, m + 1) / m)[:, None]
        out.append(((1 - t) ** 3 * p[0] + (3 * t ** 3 - 6 * t ** 2 + 4) * p[1]
                    + (-3 * t ** 3 + 3 * t ** 2 + 3 * t + 1) * p[2] + t ** 3 * p[3]) / 6)
    data = np.vstack(out)
    return data[:, :2], data[:, 2:]


def trace(draw: ImageDraw.ImageDraw, points: np.ndarray, widths: np.ndarray, fill) -> None:
    """太さの変わる線を、点ごとの丸と、間をつなぐ四角で塗る。"""
    previous = None
    for (x, y), w in zip(points.tolist(), widths.tolist()):
        r = max(0.5, w / 2)
        draw.ellipse((x - r, y - r, x + r, y + r), fill=fill)
        if previous:
            px, py, pr = previous
            dx, dy = x - px, y - py
            d = math.hypot(dx, dy)
            if d > 0.01:
                nx, ny = -dy / d, dx / d
                draw.polygon([(px + nx * pr, py + ny * pr), (x + nx * r, y + ny * r),
                              (x - nx * r, y - ny * r), (px - nx * pr, py - ny * pr)], fill=fill)
        previous = (x, y, r)


def draw_stroke(canvas: Image.Image, stroke: dict, x0: float, y0: float, k: float) -> None:
    flat = np.asarray(stroke.get("pts") or [], dtype=float)
    n = len(flat) // 2
    if n == 0:
        return
    points = (flat[:n * 2].reshape(n, 2) - (x0, y0)) * k
    base = float(stroke.get("width", 3)) * k

    def per_point(key: str, default: float) -> np.ndarray:
        v = stroke.get(key)
        return np.asarray(v, dtype=float) if isinstance(v, list) and len(v) == n else np.full(n, default)

    widths = per_point("ws", 1.0) * base
    if isinstance(stroke.get("hs"), list) and len(stroke["hs"]) == n:
        widths = (widths + per_point("hs", 1.0) * base) / 2
    curve, extra = spline(points, np.column_stack([widths]), max(2.0, base * 0.4))
    widths = extra[:, 0]
    r, g, b, a = argb(stroke.get("color", 0xFF000000))
    marker = bool(stroke.get("marker"))
    alpha = a / 255 * float(np.mean(per_point("op", 1.0)))
    if stroke.get("k") == "pencil":
        alpha *= 0.85
    if not marker and alpha > 0.97:
        trace(ImageDraw.Draw(canvas), curve, widths, (r, g, b))
        return
    # 透ける線は、重なった所が濃くならないように、1本分の型を作ってから重ねる。
    edge = float(widths.max()) / 2 + 2
    left, top = np.floor(curve.min(0) - edge).astype(int)
    right, bottom = np.ceil(curve.max(0) + edge).astype(int)
    left, top = max(0, int(left)), max(0, int(top))
    right, bottom = min(canvas.width, int(right)), min(canvas.height, int(bottom))
    if right <= left or bottom <= top:
        return
    mask = Image.new("L", (right - left, bottom - top), 0)
    trace(ImageDraw.Draw(mask), curve - (left, top), widths, 255)
    under = canvas.crop((left, top, right, bottom))
    ink = Image.new("RGB", under.size, (r, g, b))
    if marker:
        ink = ImageChops.multiply(under, ink)
        alpha = min(1.0, max(alpha, 0.5) * 0.85)
    canvas.paste(ink, (left, top), mask.point(lambda v: round(v * alpha)))


# ---------------------------------------------------------------- ページの絵

def open_image(path: str, limit: int) -> Image.Image | None:
    try:
        image = Image.open(path)
        image.draft("RGB", (limit, limit))
        image = ImageOps.exif_transpose(image)
        return image.convert("RGBA" if image.mode in ("RGBA", "LA", "PA") or "transparency" in image.info else "RGB")
    except (OSError, ValueError, Image.DecompressionBombError):
        return None


def pdf_page(path: str, index: int, size: tuple[int, int]) -> Image.Image | None:
    with tempfile.TemporaryDirectory() as folder:
        name = os.path.join(folder, "p")
        try:
            subprocess.run(["pdftoppm", "-f", str(index + 1), "-l", str(index + 1), "-singlefile", "-cropbox", "-png",
                            "-scale-to-x", str(size[0]), "-scale-to-y", str(size[1]), path, name],
                           check=True, capture_output=True, timeout=40)
            with Image.open(name + ".png") as image:
                return image.convert("RGB")
        except (OSError, subprocess.SubprocessError):
            return None


def paste_rotated(canvas: Image.Image, layer: Image.Image, cx: float, cy: float, degrees: float) -> None:
    if degrees:
        layer = layer.rotate(-degrees, resample=Image.BICUBIC, expand=True)
    at = (round(cx - layer.width / 2), round(cy - layer.height / 2))
    canvas.paste(layer, at, layer if layer.mode == "RGBA" else None)


def safe(folder: str, key: str) -> str | None:
    return os.path.join(folder, key) if key and key == os.path.basename(key) and not key.startswith(".") else None


def render(ask: dict) -> dict:
    page = ask["page"]
    ax, ay, aw, ah = ask["area"]
    x0, y0, w, h = ax, ay, aw, ah
    if ask.get("crop"):
        cx, cy, cw, ch = ask["crop"]
        x0, y0, w, h = ax + cx * aw, ay + cy * ah, cw * aw, ch * ah
    if w < 1 or h < 1:
        raise ValueError("枠が小さすぎます")
    scale = min(MAX_SIDE / max(w, h), MAX_SCALE)
    size = (max(1, round(w * scale)), max(1, round(h * scale)))
    k = scale * SS
    canvas = Image.new("RGB", (size[0] * SS, size[1] * SS), "white")
    paper = (float(page["w"]), float(page["h"]))

    background = None
    whole = (max(1, round(paper[0] * k)), max(1, round(paper[1] * k)))
    # 一部だけを大きくする時も、背景は長い辺 4096 までで読む(大きすぎる絵を作らない)。
    shrink = min(1.0, 4096 / max(whole))
    target = (max(1, round(whole[0] * shrink)), max(1, round(whole[1] * shrink)))
    if ask.get("pdf"):
        background = pdf_page(ask["pdf"], int(ask["pdfPage"]), target)
    if background is None:
        path = safe(ask["images"], str(page.get("img") or ""))
        background = open_image(path, max(target)) if path else None
    if background is not None:
        # 見える所だけを切り出して、置く大きさに合わせる。
        fx, fy = background.width / paper[0], background.height / paper[1]
        vx0, vy0 = max(0.0, x0), max(0.0, y0)
        vx1, vy1 = min(paper[0], x0 + w), min(paper[1], y0 + h)
        if vx1 > vx0 and vy1 > vy0:
            out = (max(1, round((vx1 - vx0) * k)), max(1, round((vy1 - vy0) * k)))
            part = background.resize(out, Image.LANCZOS, box=(vx0 * fx, vy0 * fy, vx1 * fx, vy1 * fy))
            canvas.paste(part, (round((vx0 - x0) * k), round((vy0 - y0) * k)), part if part.mode == "RGBA" else None)

    for note in page.get("imageNotes") or []:
        path = safe(ask["images"], str(note.get("imageKey") or note.get("img") or note.get("key") or ""))
        image = open_image(path, 2048) if path else None
        if image is None:
            continue
        l, t, iw, ih = note["rect"]
        image = image.resize((max(1, round(iw * k)), max(1, round(ih * k))), Image.LANCZOS)
        paste_rotated(canvas, image, (l + iw / 2 - x0) * k, (t + ih / 2 - y0) * k, float(note.get("rot") or note.get("rotation") or 0))

    for stroke in page.get("strokes") or []:
        draw_stroke(canvas, stroke, x0, y0, k)

    folded = {f["id"]: f for f in ask.get("folded") or []}
    for note in page.get("textNotes") or []:
        if not note.get("text") and note["id"] not in folded:
            continue
        l, t, tw, th = note["rect"]
        paste_rotated(canvas, text_layer(note, k, folded.get(note["id"])), (l + tw / 2 - x0) * k, (t + th / 2 - y0) * k,
                      float(note.get("rot") or 0))

    draw = ImageDraw.Draw(canvas)
    for sticker in page.get("stickers") or []:
        color = argb(sticker.get("color", 0xFFD4A84B))[:3]
        l, t, sw, sh = sticker["rect"]
        mask = sticker.get("mask")
        if mask and sticker.get("mw"):
            points = np.asarray(mask, dtype=float)
            points = (points[:len(points) // 2 * 2].reshape(-1, 2) + (l - x0, t - y0)) * k
            trace(draw, points, np.full(len(points), float(sticker["mw"]) * k), color)
        else:
            draw.rectangle(((l - x0) * k, (t - y0) * k, (l + sw - x0) * k, (t + sh - y0) * k), fill=color)

    image = canvas.resize(size, Image.LANCZOS)
    for side, quality in ((MAX_SIDE, 85), (1280, 82), (1024, 80), (800, 75)):
        if max(image.size) > side:
            image.thumbnail((side, side), Image.LANCZOS)
        image.save(ask["out"], "JPEG", quality=quality)
        if os.path.getsize(ask["out"]) <= MAX_BYTES:
            break
    return {"width": image.width, "height": image.height, "background": background is not None}


# ---------------------------------------------------------------- 取り込み・用紙

def import_image(ask: dict) -> dict:
    image = ImageOps.exif_transpose(Image.open(ask["file"]))
    clear = image.mode in ("RGBA", "LA", "PA") or "transparency" in image.info
    image = image.convert("RGBA" if clear else "RGB")
    limit = int(ask.get("maxPixel", 2048))
    if max(image.size) > limit:
        image.thumbnail((limit, limit), Image.LANCZOS)
    key = ask["name"] + (".png" if clear else ".jpg")
    path = safe(ask["directory"], key)
    if not path:
        raise ValueError("名前が使えません")
    image.save(path, "PNG") if clear else image.save(path, "JPEG", quality=90)
    return {"key": key, "width": image.width, "height": image.height}


def template(ask: dict) -> dict:
    w, h = int(ask["width"]), int(ask["height"])
    gap = float(ask["spacing"])
    image = Image.new("RGB", (w * SS, h * SS), argb(ask["background"])[:3])
    draw = ImageDraw.Draw(image)
    line, dot = argb(ask["line"])[:3], argb(ask["dot"])[:3]
    xs = np.arange(gap, w, gap) * SS
    ys = np.arange(gap, h, gap) * SS
    style = ask["style"]
    if style in ("horizontalLines", "grid"):
        for y in ys:
            draw.line((0, y, w * SS, y), fill=line, width=round(1.5 * SS))
    if style in ("verticalLines", "grid"):
        for x in xs:
            draw.line((x, 0, x, h * SS), fill=line, width=round(1.5 * SS))
    if style == "dotGrid":
        r = 2.2 * SS
        for y in ys:
            for x in xs:
                draw.ellipse((x - r, y - r, x + r, y + r), fill=dot)
    image.resize((w, h), Image.LANCZOS).save(ask["file"], "PNG", optimize=True)
    return {}


def main() -> int:
    with open(sys.argv[1], encoding="utf-8") as f:
        ask = json.load(f)
    answer = {"render": render, "import": import_image, "template": template}[ask["do"]](ask)
    with open(sys.argv[2], "w", encoding="utf-8") as f:
        json.dump({"ok": True, **answer}, f)
    return 0


if __name__ == "__main__":
    sys.exit(main())
