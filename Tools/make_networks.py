#!/usr/bin/env python3
"""Turns Anime4K's GLSL networks into the Metal source the app compiles at run time.

Usage: make_networks.py <folder with the .glsl files> App/Resources/AnimeNetworks.txt
Files: Anime4K_Restore_CNN_M.glsl and Anime4K_Upscale_CNN_x2_M.glsl from github.com/bloc97/Anime4K (MIT).
"""
import re, sys

def column(values):
    return "half4(" + ",".join(f"{float(v):.6g}" for v in values) + ")"

def convert(text, name):
    out, step = [], 0
    for part in text.split("//!DESC")[1:]:
        if "Depth-to-Space" in part:
            continue  # done by `shuffle`
        binds = [b for b in re.findall(r"//!BIND (\S+)", part)]
        # The picture itself is always the last texture of the final step.
        order = [b for b in binds if b != "MAIN"] + (["MAIN"] if "MAIN" in binds else [])
        place = {b: i for i, b in enumerate(order)}
        defines = {}
        for key, rest in re.findall(r"#define (go?_\d+)(?:\(x_off, y_off\))? (.*)", part):
            source = re.search(r"(conv2d\w*?_tf|MAIN)_tex", rest).group(1)
            defines[key] = (place[source], "-" if "max(-" in rest else "+" if "max(" in rest else "")
        # The last step reads single pixels: g_0 is the positive half of the first texture, and so on.
        terms = re.findall(r"mat4\(([^)]*)\) \* (go?_\d+)(?:\(([^)]*)\))?", part)
        bias = re.search(r"\+= vec4\(([^)]*)\)", part).group(1).split(",")
        reads, lines = {}, []
        for matrix, key, offset in terms:
            x, y = [int(float(v)) for v in offset.split(",")] if offset else (0, 0)
            texture, sign = defines[key]
            spot = (texture, x, y)
            reads.setdefault(spot, f"v{len(reads)}")
            value = reads[spot]
            value = {"": value, "+": f"max({value},0.0h)", "-": f"max(-{value},0.0h)"}[sign]
            numbers = matrix.split(",")
            assert len(numbers) == 16
            lines.append("r+=half4x4(" + ",".join(column(numbers[i:i + 4]) for i in range(0, 16, 4)) + f")*{value};")
        used = sorted({t for t, _, _ in reads} | ({place["MAIN"]} if "+ MAIN_tex" in part else set()))
        arguments = ", ".join(f"texture2d<half> t{t} [[texture({t})]]" for t in used)
        body = [f"half4 {v}=near(t{t},p+int2({x},{y}));" for (t, x, y), v in reads.items()]
        body += ["half4 r=" + column(bias) + ";"] + lines
        body.append(f"return half4(saturate(r.rgb+near(t{place['MAIN']},p).rgb),1);" if "+ MAIN_tex" in part else "return r;")
        out.append(f"fragment half4 {name}{step}(Point in [[stage_in]], {arguments}) {{\nint2 p=int2(in.position.xy);\n" + "\n".join(body) + "\n}")
        step += 1
    assert step == 8, step
    return "\n".join(out)

folder, target = sys.argv[1:]
licence = open(f"{folder}/Anime4K_Restore_CNN_M.glsl").read().split("//!DESC")[0].strip()
parts = [licence, "// Made by Tools/make_networks.py from Anime4K v4 (github.com/bloc97/Anime4K). Do not edit."]
for file, name in (("Anime4K_Restore_CNN_M", "restore"), ("Anime4K_Upscale_CNN_x2_M", "upscale")):
    parts.append(convert(open(f"{folder}/{file}.glsl").read(), name))
open(target, "w").write("\n".join(parts) + "\n")
