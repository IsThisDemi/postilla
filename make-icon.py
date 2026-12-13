# Draws the app icon (full-bleed for iPad, rounded for Mac).
# Usage: python3 make-icon.py <output folder>
import math, sys
from PIL import Image, ImageDraw, ImageFilter, ImageChops

S = 2048
def k(v): return v * S / 1024

def lin_gradient(size, c0, c1, angle_deg):
    w, h = size
    a = math.radians(angle_deg); dx, dy = math.cos(a), math.sin(a)
    g = Image.new("RGBA", size)
    px = g.load()
    span = abs(dx) * w + abs(dy) * h
    for y in range(h):
        for x in range(w):
            t = ((x - w / 2) * dx + (y - h / 2) * dy) / span + 0.5
            t = min(1, max(0, t))
            px[x, y] = tuple(int(c0[i] + (c1[i] - c0[i]) * t) for i in range(4))
    return g

def fast_gradient(size, c0, c1, angle_deg):
    # gradient computed at a small size and then upscaled (much faster)
    small = lin_gradient((64, 64), c0, c1, angle_deg)
    return small.resize(size, Image.BICUBIC)

def bez(p0, p1, p2, p3, n=240):
    out = []
    for i in range(n + 1):
        t = i / n
        a = (1 - t) ** 3; b = 3 * (1 - t) ** 2 * t; c = 3 * (1 - t) * t * t; e = t ** 3
        out.append((a * p0[0] + b * p1[0] + c * p2[0] + e * p3[0], a * p0[1] + b * p1[1] + c * p2[1] + e * p3[1]))
    return out

def ink_stroke(draw, pts, w0, w1, color):
    n = len(pts)
    for i, (x, y) in enumerate(pts):
        t = i / (n - 1)
        r = (w0 + (w1 - w0) * math.sin(math.pi * t)) / 2
        draw.ellipse([x - r, y - r, x + r, y + r], fill=color)

def rotate_about(img, angle, center):
    return img.rotate(angle, resample=Image.BICUBIC, center=center)

def art():
    img = Image.new("RGBA", (S, S))
    # background: ink blue with a soft light in the top left
    img.alpha_composite(fast_gradient((S, S), (34, 52, 98, 255), (10, 16, 38, 255), 55))
    glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(glow).ellipse([k(-200), k(-260), k(700), k(560)], fill=(120, 150, 230, 70))
    img.alpha_composite(glow.filter(ImageFilter.GaussianBlur(k(120))))

    # --- page (drawn upright, then rotated) ---
    page = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    px0, py0, px1, py1 = k(250), k(170), k(790), k(870)
    pmask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(pmask).rounded_rectangle([px0, py0, px1, py1], radius=k(34), fill=255)
    paper = fast_gradient((S, S), (255, 252, 243, 255), (240, 230, 210, 255), 90)
    page.paste(paper, (0, 0), pmask)
    d = ImageDraw.Draw(page)
    ink = (40, 52, 78, 255)
    lw = k(26)
    tx0 = px0 + k(150)
    rows = [k(300), k(380), k(460), k(540), k(620), k(700), k(780)]
    ends = [k(720), k(690), k(730), k(660), k(715), k(600), k(560)]
    hi = 3  # highlighted row
    hy = rows[hi]
    # highlighter drawn on the page, beneath the ink, with a chisel tip
    hmask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(hmask).polygon([(tx0 - k(30), hy - k(38)), (ends[hi] + k(46), hy - k(46)), (ends[hi] + k(36), hy + k(38)), (tx0 - k(40), hy + k(46))], fill=255)
    hmask = hmask.filter(ImageFilter.GaussianBlur(k(1.2)))
    hl = Image.new("RGBA", (S, S), (255, 205, 0, 0)); hl.putalpha(hmask.point(lambda v: int(v * 0.92)))
    page.alpha_composite(hl)
    d = ImageDraw.Draw(page)
    for i, (y, x1) in enumerate(zip(rows, ends)):
        if i == 0:
            continue
        d.rounded_rectangle([tx0, y - lw / 2, x1, y + lw / 2], radius=lw / 2, fill=ink if i == hi else (40, 52, 78, 205))
    # thicker title
    d.rounded_rectangle([tx0, rows[0] - k(20), k(610), rows[0] + k(20)], radius=k(20), fill=ink)

    # red marginal note: curly brace + cursive
    red = (214, 52, 52, 255)
    bx = px0 + k(96)
    top_y, mid_y, bot_y = rows[2] - k(26), hy, rows[4] + k(26)
    ink_stroke(d, bez((bx + k(18), top_y), (bx - k(24), top_y + k(6)), (bx + k(12), mid_y - k(30)), (bx - k(30), mid_y)), k(8), k(26), red)
    ink_stroke(d, bez((bx - k(30), mid_y), (bx + k(12), mid_y + k(30)), (bx - k(24), bot_y - k(6)), (bx + k(18), bot_y)), k(8), k(26), red)
    def cursive(x_start, x_end, y, amp, loops, seed):
        pts = []
        for i in range(401):
            t = i / 400
            x = x_start + (x_end - x_start) * t
            ph = t * loops * 2 * math.pi
            h = 0.75 + 0.25 * math.sin(t * 7.3 + seed)
            pts.append((x + k(7) * math.sin(ph + 1.2), y - t * k(5) - amp * h * (0.55 + 0.45 * math.sin(ph))))
        return pts
    global BRACKET_END
    BRACKET_END = (bx + k(18), bot_y)

    # page shadow
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle([px0 + k(10), py0 + k(34), px1 + k(10), py1 + k(34)], radius=k(34), fill=(0, 0, 10, 150))
    shadow = shadow.filter(ImageFilter.GaussianBlur(k(40)))

    angle = 7  # degrees, counterclockwise
    c = (S / 2, S / 2)
    img.alpha_composite(rotate_about(shadow, angle, c))
    img.alpha_composite(rotate_about(page, angle, c))
    # --- gold nib writing the marginal note ---
    nib = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    L = k(430); W = k(90)
    # vertical nib with its tip at (cx, ty), then rotated
    cx, ty = S / 2, S / 2 - L / 2
    left = bez((cx, ty), (cx - W * 0.25, ty + L * 0.25), (cx - W * 1.05, ty + L * 0.42), (cx - W, ty + L * 0.72), 120)
    right = bez((cx + W, ty + L * 0.72), (cx + W * 1.05, ty + L * 0.42), (cx + W * 0.25, ty + L * 0.25), (cx, ty), 120)
    poly = left + [(cx - W * 0.92, ty + L), (cx + W * 0.92, ty + L)] + right
    nmask = Image.new("L", (S, S), 0); ImageDraw.Draw(nmask).polygon(poly, fill=255)
    gold = fast_gradient((S, S), (255, 232, 150, 255), (168, 112, 28, 255), 0)
    # horizontal gradient centered on the nib
    gold = Image.new("RGBA", (S, S))
    gpx = Image.new("RGBA", (256, 1)); gp = gpx.load()
    stops = [(0, (150, 98, 24)), (0.35, (236, 190, 90)), (0.5, (255, 238, 170)), (0.62, (226, 176, 72)), (1, (128, 82, 18))]
    for i in range(256):
        t = i / 255
        for (t0, c0), (t1, c1) in zip(stops, stops[1:]):
            if t0 <= t <= t1:
                u = (t - t0) / (t1 - t0); gp[i, 0] = tuple(int(c0[j] + (c1[j] - c0[j]) * u) for j in range(3)) + (255,); break
    band = gpx.resize((int(2 * W * 1.1), S), Image.BICUBIC)
    gold.paste(band, (int(cx - W * 1.1), 0))
    nib.paste(gold, (0, 0), nmask)
    nd = ImageDraw.Draw(nib)
    # central slit and breather hole
    hole_y = ty + L * 0.52
    nd.line([(cx, ty + k(6)), (cx, hole_y)], fill=(70, 44, 10, 255), width=int(k(7)))
    nd.ellipse([cx - k(19), hole_y - k(19), cx + k(19), hole_y + k(19)], fill=(70, 44, 10, 255))
    # shoulder engraving, as on real nibs
    arc = bez((cx - W * 0.86, ty + L * 0.80), (cx - W * 0.4, ty + L * 0.70), (cx + W * 0.4, ty + L * 0.70), (cx + W * 0.86, ty + L * 0.80), 80)
    nd.line(arc, fill=(110, 70, 16, 230), width=int(k(6)), joint="curve")
    arc2 = bez((cx - W * 0.9, ty + L * 0.88), (cx - W * 0.4, ty + L * 0.79), (cx + W * 0.4, ty + L * 0.79), (cx + W * 0.9, ty + L * 0.88), 80)
    nd.line(arc2, fill=(255, 236, 170, 150), width=int(k(3)), joint="curve")
    # nib shadow
    nsh = Image.new("RGBA", (S, S), (0, 0, 0, 0)); nsh.putalpha(nmask.point(lambda v: v * 0.6).filter(ImageFilter.GaussianBlur(k(24))))
    # placement: tip on the marginal note's cursive, body toward the bottom right
    th = math.radians(angle); ex, ey = BRACKET_END[0] - S / 2, BRACKET_END[1] - S / 2
    tip_target = (S / 2 + ex * math.cos(th) + ey * math.sin(th), S / 2 - ex * math.sin(th) + ey * math.cos(th))
    nib_angle = 52  # tilt (clockwise)
    def place(layer, dx=0, dy=0):
        r = layer.rotate(nib_angle, resample=Image.BICUBIC, center=(cx, ty))
        out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
        out.paste(r, (int(tip_target[0] - cx + dx), int(tip_target[1] - ty + dy)), r)
        return out
    img.alpha_composite(place(nsh, k(18), k(30)))
    img.alpha_composite(place(nib))
    return img

base = art()
out = sys.argv[1]
base.resize((1024, 1024), Image.LANCZOS).convert("RGB").save(out + "/ios-1024.png")
mac = Image.new("RGBA", (S, S), (0, 0, 0, 0))
inner = int(k(824)); off = (S - inner) // 2; radius = int(k(185))
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([off, off, off + inner, off + inner], radius=radius, fill=255)
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(shadow).rounded_rectangle([off, off + int(k(12)), off + inner, off + inner + int(k(12))], radius=radius, fill=(0, 0, 0, 110))
mac.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(k(14))))
layer = Image.new("RGBA", (S, S), (0, 0, 0, 0)); layer.paste(base.resize((inner, inner), Image.LANCZOS), (off, off))
mac.paste(layer, (0, 0), mask)
mac.resize((1024, 1024), Image.LANCZOS).save(out + "/mac-1024.png")
