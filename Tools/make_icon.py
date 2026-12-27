"""Draws the app icon: a play mark with a slice cut through it, in the red and black of the Cinema look."""
import math, sys
import cairocffi as cairo

S = 1024
surface = cairo.ImageSurface(cairo.FORMAT_RGB24, S, S)
c = cairo.Context(surface)
bg = cairo.LinearGradient(0, 0, S, S)
bg.add_color_stop_rgb(0, .075, .018, .024); bg.add_color_stop_rgb(1, 0, 0, 0)
c.set_source(bg); c.paint()
glow = cairo.RadialGradient(690, 330, 20, 620, 420, 640)
glow.add_color_stop_rgba(0, .83, .125, .184, .34); glow.add_color_stop_rgba(1, .83, .125, .184, 0)
c.set_source(glow); c.paint()

def play(cx, cy, r, corner):
    pts = [(cx + r * math.cos(a), cy + r * math.sin(a)) for a in (0, 2 * math.pi / 3, 4 * math.pi / 3)]
    n = len(pts); c.new_path()
    for i in range(n):
        p, q, s = pts[i - 1], pts[i], pts[(i + 1) % n]
        def toward(a, b, d):
            l = math.hypot(b[0] - a[0], b[1] - a[1]); return a[0] + (b[0] - a[0]) * d / l, a[1] + (b[1] - a[1]) * d / l
        a, b = toward(q, p, corner), toward(q, s, corner)
        (c.move_to if i == 0 else c.line_to)(*a); c.curve_to(*toward(q, a, corner * .42), *toward(q, b, corner * .42), *b)
    c.close_path()

c.push_group(); c.save(); play(478, 512, 372, 120)
g = cairo.LinearGradient(250, 180, 860, 760)
g.add_color_stop_rgb(0, 1, .42, .42); g.add_color_stop_rgb(.5, .83, .125, .184); g.add_color_stop_rgb(1, .50, .03, .08)
c.set_source(g); c.fill()
c.translate(500, 512); c.rotate(math.radians(-32))
c.rectangle(-900, 40, 1800, 46); c.set_operator(cairo.OPERATOR_CLEAR); c.fill()
c.rectangle(-900, 118, 1800, 18); c.fill()
c.restore(); c.pop_group_to_source(); c.paint()
surface.write_to_png(sys.argv[1])
