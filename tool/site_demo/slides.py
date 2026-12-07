"""Draws the lecture slides used by the demo notes for the project page (site/).

Writes <out>.pdf (four 4:3 slides) and <out>.json with the boxes (mm, top-left origin) of the
items the generator annotates. Needs pycairo. Run through tool/site_demo/make.sh.
"""
import json
import math
import sys

import cairo

PT = 72 / 25.4  # points per mm
W, H = 254.0, 190.5  # slide size in mm (10 x 7.5 in)
ACCENT = (0.19, 0.0, 0.29)
GREY = (0.35, 0.35, 0.4)
FONT = "Adwaita Sans"

out = sys.argv[1]
surface = cairo.PDFSurface(out + ".pdf", W * PT, H * PT)
ctx = cairo.Context(surface)
ctx.scale(PT, PT)  # draw in mm
boxes = {}
slide = 0


def text(x, y, s, size, bold=False, color=(0.1, 0.1, 0.12), name=None):
    """Draws s with its baseline at y; returns the right end."""
    ctx.select_font_face(FONT, cairo.FONT_SLANT_NORMAL,
                         cairo.FONT_WEIGHT_BOLD if bold else cairo.FONT_WEIGHT_NORMAL)
    ctx.set_font_size(size)
    ctx.set_source_rgb(*color)
    ctx.move_to(x, y)
    ctx.show_text(s)
    ctx.new_path()
    ext = ctx.text_extents(s)
    if name:
        boxes[name] = {"page": slide, "x": x + ext.x_bearing, "y": y + ext.y_bearing,
                       "w": ext.width, "h": ext.height}
    return x + ext.x_advance


def header(title, number):
    ctx.set_source_rgb(*ACCENT)
    ctx.rectangle(0, 0, W, 24)
    ctx.fill()
    text(14, 16, title, 9, bold=True, color=(1, 1, 1))
    text(14, H - 7, "Electronics 1  ·  Lecture 4: RC filters", 3.6, color=GREY)
    text(W - 20, H - 7, str(number), 3.6, color=GREY)


def bullets(x, y, items, size=5.6, gap=12, names=()):
    for i, s in enumerate(items):
        ctx.set_source_rgb(*ACCENT)
        ctx.arc(x, y - size * 0.35, 1.0, 0, 2 * math.pi)
        ctx.fill()
        text(x + 5, y, s, size, name=names[i] if i < len(names) else None)
        y += gap
    return y


def line(*pts, width=0.6):
    ctx.set_source_rgb(0.1, 0.1, 0.12)
    ctx.set_line_width(width)
    ctx.move_to(*pts[0])
    for p in pts[1:]:
        ctx.line_to(*p)
    ctx.stroke()


def next_slide():
    global slide
    ctx.show_page()
    slide += 1


# 1: title
ctx.set_source_rgb(*ACCENT)
ctx.rectangle(0, 0, W, H)
ctx.fill()
text(22, 82, "RC filters", 16, bold=True, color=(1, 1, 1), name="title")
text(22, 98, "Electronics 1  ·  Lecture 4", 7, color=(0.85, 0.8, 0.9))
text(22, 160, "Low-pass and high-pass filters, Bode plots", 5, color=(0.85, 0.8, 0.9))
next_slide()

# 2: circuit
header("The RC low-pass", 2)
# source, resistor, capacitor, output
x0, top, bottom = 30, 60, 125
line((x0, top), (x0, 84))
ctx.new_sub_path()
ctx.arc(x0, 92.5, 8.5, 0, 2 * math.pi)
ctx.stroke()
line((x0, 101), (x0, bottom))
text(x0 - 4.5, 94.5, "~", 7)
text(x0 - 22, 95, "u", 6, name="u_in")
text(x0 - 18.5, 97, "in", 3.5)
line((x0, top), (60, top))
ctx.rectangle(60, top - 4, 24, 8)
ctx.stroke()
text(68, top - 7, "R", 5.5, name="resistor")
line((84, top), (130, top), (150, top))
line((115, top), (115, 88))
line((106, 88), (124, 88), width=1.0)
line((106, 93), (124, 93), width=1.0)
line((115, 93), (115, bottom))
text(128, 93, "C", 5.5, name="capacitor")
line((x0, bottom), (150, bottom))
for y in (top, bottom):
    ctx.new_sub_path()
    ctx.arc(152, y, 1.6, 0, 2 * math.pi)
    ctx.stroke()
text(158, 95, "u", 6, name="u_out")
text(161.5, 97, "out", 3.5)
bullets(30, 148, ["Capacitor:  Z_C = 1 / (jωC)",
                  "Voltage divider:  H(jω) = Z_C / (R + Z_C)"],
        names=["zc", "divider"])
next_slide()

# 3: transfer function
header("Transfer function", 3)
text(40, 58, "H(jω)  =  1 / (1 + jωRC)", 9, name="h")
bullets(30, 92, ["Cutoff frequency:  f_c = 1 / (2πRC)",
                 "At f_c:  |H| = 1/√2,  i.e. −3 dB,  phase −45°",
                 "Above f_c:  −20 dB per decade",
                 "Below f_c:  H ≈ 1  (signal passes)"],
        gap=14, names=["fc", "at_fc", "slope", "below"])
next_slide()

# 4: example
header("Example", 4)
bullets(30, 52, ["R = 1.6 kΩ,  C = 100 nF", "Cutoff frequency  f_c = ?", "Attenuation at 10 kHz = ?"],
        gap=16, names=["values", "q_fc", "q_att"])
surface.finish()

with open(out + ".json", "w") as f:
    json.dump({"width": W, "height": H, "pages": slide + 1, "boxes": boxes}, f, indent=1)
print(out + ".pdf", slide + 1, "slides")
