#!/usr/bin/env python3
"""Renders a made-up Replay Buffer clip for the README media: a desktop where Notes is sharp and the censored apps
(Messages, and Mail behind Notes) are pixelated, as Replay Buffer records them. Nothing here comes from a real screen.

Usage: scripts/make-censor-clip.py <out.mp4>   (needs Pillow and ffmpeg)
"""
import os, subprocess, sys, tempfile
from PIL import Image, ImageDraw, ImageFont, ImageFilter

W, H, FPS, SECONDS = 1280, 720, 30, 5
OUT = sys.argv[1]


def font(size, bold=False):
    for path in ["/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Helvetica.ttc", "/Library/Fonts/Arial.ttf"]:
        if os.path.exists(path):
            try:
                f = ImageFont.truetype(path, size)
                if bold:
                    try: f.set_variation_by_name("Bold")
                    except Exception: pass
                return f
            except Exception:
                continue
    return ImageFont.load_default()


F_TITLE, F_TEXT, F_BIG, F_SMALL = font(15, True), font(17), font(24, True), font(14)


def wallpaper():
    img = Image.new("RGB", (W, H))
    px = img.load()
    for y in range(H):
        for x in range(0, W):
            t, u = x / W, y / H
            px[x, y] = (int(18 + 40 * t), int(40 + 60 * (1 - u) + 20 * t), int(70 + 90 * (1 - u)))
    return img


WALL = wallpaper()


def window(size, title, light=True):
    w, h = size
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    bg = (250, 250, 250, 255) if light else (40, 42, 48, 255)
    d.rounded_rectangle([0, 0, w - 1, h - 1], 14, fill=bg)
    d.rounded_rectangle([0, 0, w - 1, 40], 14, fill=(232, 232, 234, 255) if light else (54, 56, 62, 255))
    d.rectangle([0, 26, w - 1, 40], fill=(232, 232, 234, 255) if light else (54, 56, 62, 255))
    for i, c in enumerate([(255, 95, 87), (254, 188, 46), (40, 200, 64)]):
        d.ellipse([16 + i * 22, 14, 30 + i * 22, 28], fill=c + (255,))
    d.text((w / 2, 20), title, font=F_TITLE, fill=(60, 60, 60, 255) if light else (220, 220, 220, 255), anchor="mm")
    return layer, d


def pixelate(layer, block=16):
    small = layer.resize((max(1, layer.width // block), max(1, layer.height // block)), Image.BOX)
    big = small.resize(layer.size, Image.NEAREST)
    big.putalpha(layer.getchannel("A"))
    return big


NOTE = ["Weekend trip", "", "• Train tickets — Friday 18:40", "• Pack the camera charger", "• Museum opens at 10:00",
        "• Dinner booked for two", "• Water the plants before leaving"]
CHAT = [("in", "Are we still on for Friday?"), ("out", "Yes! Train at 18:40"), ("in", "Great, see you at the station"),
        ("out", "Bring the tickets 😊"), ("in", "My address is 21 Example Street, flat 4"), ("out", "Code for the door is 4471")]
MAIL = ["Inbox", "Bank statement — December", "Your order has shipped", "Re: contract draft", "Password reset request"]


def notes_window(t):
    layer, d = window((520, 470), "Notes")
    chars = int(t * 55)
    y = 64
    for i, line in enumerate(NOTE):
        shown = line[:max(0, chars)]
        chars -= len(line) + 4
        d.text((28, y), shown, font=F_BIG if i == 0 else F_TEXT, fill=(30, 30, 30, 255))
        y += 44 if i == 0 else 34
        if chars <= 0:
            if (int(t * 2) % 2) == 0:
                bbox = d.textbbox((28, y - (44 if i == 0 else 34)), shown, font=F_BIG if i == 0 else F_TEXT)
                d.rectangle([bbox[2] + 2, bbox[1], bbox[2] + 4, bbox[3]], fill=(0, 122, 255, 255))
            break
    return layer


def messages_window(t):
    layer, d = window((520, 520), "Messages")
    shown = min(len(CHAT), 3 + int(t / 1.2))
    y = 64
    for side, text in CHAT[:shown]:
        tw = d.textlength(text, font=F_TEXT)
        if side == "out":
            d.rounded_rectangle([520 - 36 - tw, y, 500, y + 38], 18, fill=(10, 132, 255, 255))
            d.text((520 - 28 - tw, y + 9), text, font=F_TEXT, fill=(255, 255, 255, 255), embedded_color=True)
        else:
            d.rounded_rectangle([20, y, 44 + tw, y + 38], 18, fill=(229, 229, 234, 255))
            d.text((32, y + 9), text, font=F_TEXT, fill=(20, 20, 20, 255), embedded_color=True)
        y += 54
    d.rounded_rectangle([20, 470, 500, 504], 17, outline=(200, 200, 205, 255), width=2)
    d.text((38, 478), "iMessage", font=F_SMALL, fill=(150, 150, 155, 255))
    return layer


def mail_window():
    layer, d = window((470, 330), "Mail")
    y = 58
    for i, line in enumerate(MAIL):
        d.text((24, y), line, font=F_BIG if i == 0 else F_TEXT, fill=(30, 30, 30, 255))
        if i:
            d.line([24, y + 30, 446, y + 30], fill=(225, 225, 228, 255))
        y += 50 if i == 0 else 48
    return layer


def cursor(d, x, y):
    pts = [(x, y), (x, y + 24), (x + 6, y + 18), (x + 11, y + 28), (x + 15, y + 26), (x + 10, y + 16), (x + 18, y + 16)]
    d.polygon(pts, fill=(0, 0, 0), outline=(255, 255, 255))


def shadow(frame, box):
    sh = Image.new("RGBA", frame.size, (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle([box[0] + 4, box[1] + 10, box[2] + 4, box[3] + 14], 16, fill=(0, 0, 0, 110))
    return Image.alpha_composite(frame, sh.filter(ImageFilter.GaussianBlur(14)))


def frame(i):
    t = i / FPS
    img = WALL.copy().convert("RGBA")
    d = ImageDraw.Draw(img)
    d.rectangle([0, 0, W, 26], fill=(20, 22, 28, 255))
    d.text((18, 5), "Notes    File    Edit    Format    View    Window", font=F_SMALL, fill=(235, 235, 235, 255))
    d.text((W - 18, 5), "Fri 18:02", font=F_SMALL, fill=(235, 235, 235, 255), anchor="ra")
    # Mail (censored) sits behind Notes: only the part that shows is pixelated, Notes in front stays sharp.
    mail = pixelate(mail_window())
    img = shadow(img, (40, 330, 510, 660))
    img.alpha_composite(mail, (40, 330))
    img = shadow(img, (150, 90, 670, 560))
    img.alpha_composite(notes_window(t), (150, 90))
    msg = pixelate(messages_window(t))
    img = shadow(img, (720, 120, 1240, 640))
    img.alpha_composite(msg, (720, 120))
    d = ImageDraw.Draw(img)
    k = min(1, t / SECONDS)
    cursor(d, int(560 + 420 * k), int(300 + 160 * k * k))
    return img.convert("RGB")


with tempfile.TemporaryDirectory() as tmp:
    for i in range(FPS * SECONDS):
        frame(i).save(os.path.join(tmp, f"f{i:04d}.png"))
    subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-framerate", str(FPS), "-i", os.path.join(tmp, "f%04d.png"),
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "18", OUT], check=True)
print("censor clip:", OUT)
