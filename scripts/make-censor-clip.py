#!/usr/bin/env python3
"""Renders a made-up Replay Buffer clip for the README media: a Discord-style chat window is open, a WhatsApp-style
window opens in front of it and is dragged around. WhatsApp is a censored app, so it is pixelated from its very first
frame and the cover follows it everywhere. Both windows are drawn here with invented names and messages: nothing comes
from a real screen or a real app.

Usage: scripts/make-censor-clip.py <out.mp4> [<out.gif>]   (needs Pillow and ffmpeg)
"""
import math, os, subprocess, sys, tempfile
from PIL import Image, ImageDraw, ImageFont, ImageFilter

W, H, FPS, SECONDS = 1280, 720, 30, 8
OUT = sys.argv[1]
GIF = sys.argv[2] if len(sys.argv) > 2 else None


def font(size, weight="Regular"):
    for path in ["/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Helvetica.ttc"]:
        if os.path.exists(path):
            f = ImageFont.truetype(path, size)
            try: f.set_variation_by_name(weight)
            except Exception: pass
            return f
    return ImageFont.load_default()


F = {k: font(*v) for k, v in {"title": (14, "Semibold"), "text": (15,), "name": (15, "Semibold"), "small": (12,),
                               "chan": (15, "Medium"), "head": (16, "Bold"), "menu": (14,), "menub": (14, "Bold")}.items()}


def wallpaper():
    img = Image.new("RGB", (W, H))
    px = img.load()
    for y in range(H):
        for x in range(W):
            t, u = x / W, y / H
            px[x, y] = (int(30 + 50 * t * (1 - u)), int(24 + 30 * u), int(60 + 70 * (1 - u) + 30 * t))
    return img


WALL = wallpaper()


def traffic(d, x, y):
    for i, c in enumerate([(255, 95, 87), (254, 188, 46), (40, 200, 64)]):
        d.ellipse([x + i * 20, y, x + 12 + i * 20, y + 12], fill=c + (255,))


# ---- Discord-style window (always sharp: not a censored app) ---------------------------------------------------------
DISCORD_MSGS = [
    ("nova", (88, 101, 242), "anyone up for a match tonight?"),
    ("kaan_92", (237, 66, 69), "after 9 works for me"),
    ("pixelfox", (59, 165, 93), "I'll record it, the replay buffer is on"),
    ("nova", (88, 101, 242), "nice, clip the last round"),
    ("mira", (250, 166, 26), "joining voice in 5"),
    ("kaan_92", (237, 66, 69), "bring snacks"),
]


def discord(t):
    w, h = 900, 560
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([0, 0, w - 1, h - 1], 12, fill=(49, 51, 56, 255))
    # server rail
    d.rounded_rectangle([0, 0, 72, h - 1], 12, fill=(30, 31, 34, 255)); d.rectangle([40, 0, 72, h - 1], fill=(30, 31, 34, 255))
    traffic(d, 14, 14)
    for i, c in enumerate([(88, 101, 242), (59, 165, 93), (237, 66, 69), (250, 166, 26)]):
        d.rounded_rectangle([14, 50 + i * 58, 58, 94 + i * 58], 16 if i == 0 else 22, fill=c + (255,))
    # channels
    d.rectangle([72, 0, 290, h - 1], fill=(43, 45, 49, 255))
    d.text((88, 18), "Weekend Squad", font=F["head"], fill=(242, 243, 245, 255))
    d.line([72, 50, 290, 50], fill=(30, 31, 34, 255), width=2)
    for i, ch in enumerate(["general", "clips", "game-night", "off-topic", "music"]):
        y = 70 + i * 34
        if i == 0: d.rounded_rectangle([80, y - 6, 282, y + 22], 6, fill=(64, 66, 73, 255))
        d.text((92, y), "#  " + ch, font=F["chan"], fill=(242, 243, 245, 255) if i == 0 else (148, 155, 164, 255))
    d.text((88, 270), "VOICE", font=F["small"], fill=(148, 155, 164, 255))
    d.text((92, 294), "🔊  Lobby", font=F["chan"], fill=(148, 155, 164, 255), embedded_color=True)
    # chat
    d.text((310, 18), "#  general", font=F["head"], fill=(242, 243, 245, 255))
    d.line([290, 50, w, 50], fill=(30, 31, 34, 255), width=2)
    shown = min(len(DISCORD_MSGS), 4 + int(max(0, t - 0.5) / 1.6))
    y = 70
    for name, col, text in DISCORD_MSGS[:shown]:
        d.ellipse([310, y, 346, y + 36], fill=col + (255,))
        d.text((328, y + 18), name[0].upper(), font=F["name"], fill=(255, 255, 255, 255), anchor="mm")
        d.text((360, y), name, font=F["name"], fill=col + (255,))
        d.text((360, y + 20), text, font=F["text"], fill=(219, 222, 225, 255), embedded_color=True)
        y += 62
    d.rounded_rectangle([306, h - 60, w - 18, h - 18], 8, fill=(56, 58, 64, 255))
    d.text((322, h - 48), "Message #general", font=F["text"], fill=(128, 132, 142, 255))
    return img


# ---- WhatsApp-style window (a censored app: only ever shown pixelated) -----------------------------------------------
CHATS = [("Mom", "Did you get home safe?", "18:02"), ("Bank Alerts", "Card payment 42.90", "17:48"),
         ("Deniz", "here's the address", "17:30"), ("Work group", "Meeting moved to 10:00", "16:55"),
         ("Ali", "voice message (0:14)", "15:12"), ("Doctor's office", "Your appointment is confirmed", "11:40")]


def whatsapp():
    w, h = 420, 470
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([0, 0, w - 1, h - 1], 12, fill=(17, 27, 33, 255))
    d.rounded_rectangle([0, 0, w - 1, 56], 12, fill=(32, 44, 51, 255)); d.rectangle([0, 30, w - 1, 56], fill=(32, 44, 51, 255))
    traffic(d, 14, 22)
    d.text((80, 18), "Chats", font=F["head"], fill=(233, 237, 239, 255))
    d.rounded_rectangle([14, 68, w - 14, 100], 8, fill=(32, 44, 51, 255))
    d.text((30, 76), "Search", font=F["text"], fill=(134, 150, 160, 255))
    y = 114
    for i, (name, msg, tm) in enumerate(CHATS):
        d.ellipse([16, y, 64, y + 48], fill=[(0, 168, 132), (83, 189, 235), (255, 170, 80), (180, 120, 230), (240, 110, 110), (120, 200, 120)][i] + (255,))
        d.text((78, y + 4), name, font=F["name"], fill=(233, 237, 239, 255))
        d.text((78, y + 26), msg, font=F["text"], fill=(134, 150, 160, 255), embedded_color=True)
        d.text((w - 18, y + 6), tm, font=F["small"], fill=(0, 168, 132, 255) if i < 2 else (134, 150, 160, 255), anchor="ra")
        if i < 2:
            d.ellipse([w - 40, y + 26, w - 20, y + 46], fill=(0, 168, 132, 255))
            d.text((w - 30, y + 36), str(2 - i), font=F["small"], fill=(17, 27, 33, 255), anchor="mm")
        y += 64
    return img


def pixelate(layer, block=18):
    small = layer.resize((max(1, layer.width // block), max(1, layer.height // block)), Image.BOX)
    big = small.resize(layer.size, Image.NEAREST)
    big.putalpha(layer.getchannel("A"))
    return big


WA = pixelate(whatsapp())     # never drawn sharp, not even for one frame


def shadow_for(size, radius=22, alpha=120):
    w, h = size
    sh = Image.new("RGBA", (w + 80, h + 80), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle([40, 52, 40 + w, 52 + h], 14, fill=(0, 0, 0, alpha))
    return sh.filter(ImageFilter.GaussianBlur(radius))


WA_SHADOW = shadow_for(WA.size)
DC_SHADOW = shadow_for((900, 560))


def ease(k):
    k = max(0.0, min(1.0, k)); return k * k * (3 - 2 * k)


# WhatsApp opens at 0.8 s, the cursor grabs its title bar at 1.7 s and drags it along a loop until 7.0 s (early, so the
# tour's 3.6 s scene already shows it moving).
OPEN_AT, GRAB_AT, DROP_AT = 0.8, 1.7, 7.0
HOME = (800, 140)


def wa_pos(t):
    if t < DROP_AT and t >= GRAB_AT:
        k = (t - GRAB_AT) / (DROP_AT - GRAB_AT)
        a = ease(min(1, k * 1.1)) * 2 * math.pi
        # a wide loop over the Discord window and back, always on screen
        return (HOME[0] - 330 * (1 - math.cos(a)), HOME[1] + 80 * math.sin(a) + 40 * math.sin(2 * a))
    return HOME


def cursor(d, x, y, pressed):
    pts = [(x, y), (x, y + 24), (x + 6, y + 18), (x + 11, y + 28), (x + 15, y + 26), (x + 10, y + 16), (x + 18, y + 16)]
    d.polygon(pts, fill=(0, 0, 0), outline=(255, 255, 255))
    if pressed:
        d.ellipse([x - 9, y - 9, x + 9, y + 9], outline=(255, 255, 255, 180), width=2)


def frame(i):
    t = i / FPS
    img = WALL.copy().convert("RGBA")
    d = ImageDraw.Draw(img)
    front = "WhatsApp" if t >= OPEN_AT else "Discord"
    d.rectangle([0, 0, W, 26], fill=(18, 18, 24, 255))
    d.text((40, 5), front, font=F["menub"], fill=(240, 240, 240, 255))
    d.text((40 + d.textlength(front, font=F["menub"]) + 22, 5), "File    Edit    View    Window    Help", font=F["menu"], fill=(225, 225, 225, 255))
    d.text((W - 18, 5), "Sat 21:04", font=F["menu"], fill=(235, 235, 235, 255), anchor="ra")
    img.alpha_composite(DC_SHADOW, (40 - 40, 80 - 40))
    img.alpha_composite(discord(t), (40, 80))
    # WhatsApp: appears (scale + fade), already covered.
    if t >= OPEN_AT:
        k = ease((t - OPEN_AT) / 0.3)
        x, y = wa_pos(t)
        wa = WA
        if k < 1:
            s = 0.92 + 0.08 * k
            wa = WA.resize((int(WA.width * s), int(WA.height * s)), Image.LANCZOS)
            a = wa.getchannel("A").point(lambda v: int(v * k)); wa.putalpha(a)
            x += (WA.width - wa.width) / 2; y += (WA.height - wa.height) / 2
        img.alpha_composite(WA_SHADOW, (int(x) - 40, int(y) - 40))
        img.alpha_composite(wa, (int(x), int(y)))
    # Cursor: from Discord's chat to WhatsApp's title bar, then dragging it.
    d = ImageDraw.Draw(img, "RGBA")
    grab = (HOME[0] + 210, HOME[1] + 28)
    if t < GRAB_AT:
        k = ease((t - 0.5) / (GRAB_AT - 0.5))
        cx, cy = 520 + (grab[0] - 520) * k, 520 + (grab[1] - 520) * k
        pressed = False
    else:
        x, y = wa_pos(t)
        cx, cy = x + 210, y + 28
        pressed = t < DROP_AT
    cursor(d, int(cx), int(cy), pressed)
    # A badge that says what is going on.
    d.rounded_rectangle([20, H - 58, 470, H - 18], 12, fill=(0, 0, 0, 170))
    d.ellipse([36, H - 44, 48, H - 32], fill=(255, 69, 58, 255))
    d.text((58, H - 47), "Replay Buffer  ·  WhatsApp is censored", font=F["name"], fill=(255, 255, 255, 255))
    return img.convert("RGB")


with tempfile.TemporaryDirectory() as tmp:
    for i in range(FPS * SECONDS):
        frame(i).save(os.path.join(tmp, f"f{i:04d}.png"))
    subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-framerate", str(FPS), "-i", os.path.join(tmp, "f%04d.png"),
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "18", OUT], check=True)
    if GIF:
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-framerate", str(FPS), "-i", os.path.join(tmp, "f%04d.png"),
                        "-vf", "fps=15,scale=800:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];"
                               "[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle", GIF], check=True)
print("censor clip:", OUT, GIF or "")
