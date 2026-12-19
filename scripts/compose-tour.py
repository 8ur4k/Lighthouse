#!/usr/bin/env python3
"""Puts the README tour together from demo-mode recordings (scripts/make-media.sh runs it).

Each scene is a short recording of the demo window: it starts on the whole window, then glides in to the part that
matters, with a caption under it. The launch animation comes first and a closing card last.

Usage: scripts/compose-tour.py <scenes.json> <intro-frames-dir> <out-frames-dir> <fps>
scenes.json: [{"dir": "...", "region": [x0, y0, x1, y1], "title": "...", "text": "..."}, ...]
A scene dir holds f00001.png… and times.txt (one capture time per frame, seconds from the scene's start).
"""
import glob, json, os, sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont

SCENES, INTRO, OUT, FPS = json.load(open(sys.argv[1])), sys.argv[2], sys.argv[3], float(sys.argv[4])
W, H = 1600, 1000
BOX = (135, 34, 1465, 814)            # where the picture goes (the intro's window size), aspect ≈ the window's
BW, BH = BOX[2] - BOX[0], BOX[3] - BOX[1]
SCENE_SECONDS, ZOOM_START, ZOOM_LEN = 3.6, 0.55, 0.9
os.makedirs(OUT, exist_ok=True)


def font(size, weight="Regular"):
    for p in ["/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Helvetica.ttc"]:
        if os.path.exists(p):
            f = ImageFont.truetype(p, size)
            try: f.set_variation_by_name(weight)
            except Exception: pass
            return f
    return ImageFont.load_default()


F_TITLE, F_TEXT, F_STEP = font(46, "Bold"), font(27), font(20, "Semibold")


def background():
    """The intro's gradient, so the tour continues where the launch animation ends."""
    img = Image.new("RGB", (W, H))
    a, b, c = (26, 31, 56), (51, 26, 61), (13, 41, 51)
    px = img.load()
    for y in range(H):
        for x in range(W):
            t = (x / W + y / H) / 2
            if t < 0.5:
                k = t / 0.5; col = tuple(int(a[i] + (b[i] - a[i]) * k) for i in range(3))
            else:
                k = (t - 0.5) / 0.5; col = tuple(int(b[i] + (c[i] - b[i]) * k) for i in range(3))
            px[x, y] = col
    return img


BG = background()
MASK = Image.new("L", (BW, BH), 0)
ImageDraw.Draw(MASK).rounded_rectangle([0, 0, BW - 1, BH - 1], 18, fill=255)
SHADOW = Image.new("RGBA", (W, H), (0, 0, 0, 0))
ImageDraw.Draw(SHADOW).rounded_rectangle([BOX[0], BOX[1] + 14, BOX[2], BOX[3] + 14], 18, fill=(0, 0, 0, 150))
SHADOW = SHADOW.filter(ImageFilter.GaussianBlur(26))


def ease(k):
    k = max(0.0, min(1.0, k))
    return k * k * (3 - 2 * k)


def fit_region(r, iw, ih):
    """The region grown to the box's aspect ratio around its centre, kept inside the picture."""
    x0, y0, x1, y1 = r
    cx, cy, w, h = (x0 + x1) / 2, (y0 + y1) / 2, x1 - x0, y1 - y0
    aspect = BW / BH
    if w / h < aspect: w = h * aspect
    else: h = w / aspect
    w, h = min(w, iw), min(h, ih)
    x0 = min(max(0, cx - w / 2), iw - w); y0 = min(max(0, cy - h / 2), ih - h)
    return (x0, y0, x0 + w, y0 + h)


def caption(img, title, text, alpha, step, total):
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    a = int(255 * alpha)
    d.text((W / 2, 868), title, font=F_TITLE, fill=(255, 255, 255, a), anchor="mm")
    d.text((W / 2, 922), text, font=F_TEXT, fill=(200, 208, 222, a), anchor="mm")
    # progress dots
    gap, r = 22, 5
    x = W / 2 - (total - 1) * gap / 2
    for i in range(total):
        on = i == step
        d.ellipse([x + i * gap - r, 968 - r, x + i * gap + r, 968 + r], fill=(94, 214, 255, 255) if on else (255, 255, 255, 70))
    img.alpha_composite(layer)


n = 0
def emit(img):
    global n
    n += 1
    img.convert("RGB").save(os.path.join(OUT, f"t{n:05d}.png"))


# 1. Launch animation (rendered at 1600×1000 already); every frame kept at its own rate, resampled to FPS.
intro = sorted(glob.glob(os.path.join(INTRO, "f*.png")))
step = 30.0 / FPS
i = 0.0
while int(i) < len(intro):
    emit(Image.open(intro[int(i)]).convert("RGBA").resize((W, H)))
    i += step
last_intro = Image.open(intro[-1]).convert("RGBA").resize((W, H))

# 2. Scenes.
for si, sc in enumerate(SCENES):
    frames = sorted(glob.glob(os.path.join(sc["dir"], "f*.png")))
    times = [float(t) for t in open(os.path.join(sc["dir"], "times.txt")).read().split()]
    first = Image.open(frames[0])
    iw, ih = first.size
    region = fit_region(sc["region"], iw, ih)
    count = int(SCENE_SECONDS * FPS)
    cache = {}
    for k in range(count):
        t = k / FPS
        j = max([idx for idx, tt in enumerate(times) if tt <= t] or [0])
        if j not in cache:
            cache = {j: Image.open(frames[j]).convert("RGB")}
        shot = cache[j]
        z = ease((t - ZOOM_START) / ZOOM_LEN) if sc.get("zoom", True) else 0
        full = (0, 0, iw, ih)
        crop = tuple(full[q] + (region[q] - full[q]) * z for q in range(4))
        pic = shot.crop(tuple(int(round(v)) for v in crop)).resize((BW, BH), Image.LANCZOS)
        frame = BG.copy().convert("RGBA")
        frame.alpha_composite(SHADOW)
        frame.paste(pic, (BOX[0], BOX[1]), MASK)
        caption(frame, sc["title"], sc["text"], ease(t / 0.35), si, len(SCENES))
        if si == 0 and t < 0.4:   # cross-fade from the launch animation's last frame
            frame = Image.blend(last_intro, frame, ease(t / 0.4))
        emit(frame)

# 3. Closing card.
icon = None
for p in [os.path.join(os.path.dirname(__file__), "..", "dist", "Lighthouse.app", "Contents", "Resources", "AppIcon.icns")]:
    try: icon = Image.open(p).convert("RGBA").resize((220, 220), Image.LANCZOS)
    except Exception: pass
for k in range(int(2.6 * FPS)):
    frame = BG.copy().convert("RGBA")
    a = ease(k / (0.5 * FPS))
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    if icon is not None:
        ic = icon.copy(); ic.putalpha(ic.getchannel("A").point(lambda v: int(v * a)))
        layer.alpha_composite(ic, (W // 2 - 110, 300))
    d.text((W / 2, 590), "Lighthouse", font=font(78, "Bold"), fill=(255, 255, 255, int(255 * a)), anchor="mm")
    d.text((W / 2, 660), "Keeps watch over your Mac · free and open source · macOS 26+", font=F_TEXT,
           fill=(200, 208, 222, int(255 * a)), anchor="mm")
    frame.alpha_composite(layer)
    emit(frame)
print("frames:", n)
