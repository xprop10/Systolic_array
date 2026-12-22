"""routed def shapes on one layer, for m4_fix and v1_fix"""
import argparse
import re
from collections import defaultdict
from pathlib import Path

FIXED = None      # power, pins, macros: never extended

ORIENT = {"N": (1, 0, 0, 1), "S": (-1, 0, 0, -1), "E": (0, -1, 1, 0), "W": (0, 1, -1, 0),
          "FN": (-1, 0, 0, 1), "FS": (1, 0, 0, -1), "FE": (0, 1, 1, 0), "FW": (0, -1, -1, 0)}
RECT = r"RECT ([-\d.]+) ([-\d.]+) ([-\d.]+) ([-\d.]+)"


def transform(rect, orient, origin, size=(0, 0)):
    """place a cell rect def-style"""
    a, b, c, d = ORIENT[orient]
    xs = [a * x + b * y for x in (rect[0], rect[2]) for y in (rect[1], rect[3])]
    ys = [c * x + d * y for x in (rect[0], rect[2]) for y in (rect[1], rect[3])]
    w, h = size
    bx = [a * x + b * y for x in (0, w) for y in (0, h)]
    by = [c * x + d * y for x in (0, w) for y in (0, h)]
    dx, dy = origin[0] - min(bx), origin[1] - min(by)
    return (min(xs) + dx, min(ys) + dy, max(xs) + dx, max(ys) + dy)


def section(text, name):
    """the lines between NAME n ; and END NAME"""
    found = re.search(rf"\n{name} \d+ ;(.*?)\nEND {name}", text, re.S)
    return found[1] if found else ""


def entries(text, name):
    """a section's "- ..." entries"""
    return re.split(r"\n\s*- ", section(text, name))[1:]


def shift(rect, x, y):
    return (x + rect[0], y + rect[1], x + rect[2], y + rect[3])


def lef_widths(text, um):
    widths = {}
    for m in re.finditer(r"^LAYER (\S+)\s*\n(.*?)^END \1", text, re.M | re.S):
        width = re.search(r"^\s*WIDTH ([\d.]+)\s*;", m[2], re.M)
        if width and "ROUTING" in m[2]:
            widths[m[1]] = um(width[1])
    return widths


def lef_vias(text, um):
    vias = {}
    for m in re.finditer(r"^VIA (\S+).*?\n(.*?)^END \1", text, re.M | re.S):
        shapes = defaultdict(list)
        for name, body in re.findall(r"LAYER (\S+) ;(.*?)(?=LAYER|\Z)", m[2], re.S):
            for r in re.findall(RECT, body):
                shapes[name].append(tuple(um(v) for v in r))
        vias[m[1]] = dict(shapes)
    return vias


def lef_macros(text, um, layer):
    """{macro: (size, [(rect, pin)])}, pin None for obstructions"""
    macros = {}
    for m in re.finditer(r"^MACRO (\S+)\s*\n(.*?)^END \1", text, re.M | re.S):
        size = re.search(r"SIZE ([\d.]+) BY ([\d.]+)", m[2])
        parts = re.findall(r"^\s*PIN (\S+)\s*\n(.*?)^\s*END \1", m[2], re.M | re.S)
        parts += [(None, b) for b in re.findall(r"^\s*OBS\s*\n(.*?)^\s*END\b", m[2], re.M | re.S)]
        rects = [(tuple(um(v) for v in r), pin) for pin, part in parts
                 for name, body in re.findall(r"LAYER (\S+) ;(.*?)(?=LAYER|END|\Z)", part, re.S)
                 if name == layer for r in re.findall(RECT, body)]
        if rects and size:
            macros[m[1]] = ((um(size[1]), um(size[2])), rects)
    return macros


def read_lefs(paths, dbu, layer):
    """vias, macros and layer widths from the lefs, in dbu"""
    vias, macros, widths = {}, {}, {}
    um = lambda v: round(float(v) * dbu)
    for path in paths:
        text = Path(path).read_text(errors="replace")
        widths.update(lef_widths(text, um))
        vias.update(lef_vias(text, um))
        macros.update(lef_macros(text, um, layer))
    return vias, macros, widths


def rule_via(body):
    """(layer, rect) of both metals of a via made by a rule, none for a drawn one"""
    rule = re.search(r"CUTSIZE (\d+) (\d+).*?LAYERS (\S+) (\S+) (\S+).*?CUTSPACING (\d+) (\d+).*?"
                     r"ENCLOSURE (\d+) (\d+) (\d+) (\d+)", body, re.S)
    if not rule:
        return []
    cw, ch, bottom, _, top, *rest = rule.groups()
    cw, ch, sx, sy, bx, by, tx, ty = map(int, (cw, ch, *rest))
    rows, cols = map(int, re.search(r"ROWCOL (\d+) (\d+)", body).groups()) if "ROWCOL" in body else (1, 1)
    w, h = cols * cw + (cols - 1) * sx, rows * ch + (rows - 1) * sy
    return [(metal, (-w // 2 - x, -h // 2 - y, w // 2 + x, h // 2 + y)) for metal, x, y in ((bottom, bx, by), (top, tx, ty))]


def def_vias(text):
    """the def's own VIAS"""
    vias = {}
    for m in re.finditer(r"- (\S+)(.*?);", section(text, "VIAS"), re.S):
        shapes = defaultdict(list)
        for name, *r in re.findall(r"RECT (\S+) \( (-?\d+) (-?\d+) \) \( (-?\d+) (-?\d+) \)", m[2]):
            shapes[name].append(tuple(map(int, r)))
        for name, rect in rule_via(m[2]):
            shapes[name].append(rect)
        vias[m[1]] = dict(shapes)
    return vias


def segment(a, b, width):
    """the wire from a to b, each (x, y, extension). none if diagonal"""
    (ax, ay, ae), (bx, by, be), half = a, b, width // 2
    if ay == by:
        return (min(ax, bx) - (ae if ax < bx else be), by - half, max(ax, bx) + (be if ax < bx else ae), by + half)
    if ax == bx:
        return (bx - half, min(ay, by) - (ae if ay < by else be), bx + half, max(ay, by) + (be if ay < by else ae))
    return None


def next_point(vals, prev, width):
    """( x y [ext] ), * repeats the last point's value"""
    x = prev[0] if vals[0] == "*" else int(vals[0])
    y = prev[1] if vals[1] == "*" else int(vals[1])
    return x, y, int(vals[2]) if len(vals) > 2 and vals[2] != "*" else width // 2


def net_shapes(tokens, special, vias, widths, layer):
    """one net's rects on layer: walks its routing word by word"""
    i, on, width, prev, rects = 0, None, 0, None, []
    while i < len(tokens):
        t = tokens[i]
        if t in ("ROUTED", "FIXED", "COVER", "SHIELD", "NEW", "NOSHIELD"):
            i += t == "SHIELD"
            on, prev, i = tokens[i + 1], None, i + 2
            width = widths.get(on, 0)
            if special and i < len(tokens) and tokens[i].isdigit():
                width, i = int(tokens[i]), i + 1
        elif t == "(" and on:
            end = tokens.index(")", i)
            point = next_point(tokens[i + 1:end], prev, width)
            rect = segment(prev, point, width) if prev is not None and on == layer else None
            if rect:
                rects.append(rect)
            prev, i = point, end + 1
        elif t == "RECT" and prev is not None:
            end = tokens.index(")", i + 1)
            if on == layer:
                rects.append(shift(tuple(map(int, tokens[i + 2:end])), *prev[:2]))
            i = end + 1
        elif t == "VIRTUAL":
            end = tokens.index(")", i + 1)
            prev, i = (int(tokens[i + 2]), int(tokens[i + 3]), 0), end + 1
        else:
            if t in vias and prev is not None:
                rects += [shift(r, *prev[:2]) for r in vias[t].get(layer, [])]
                metals = [name for name in vias[t] if name in widths]
                if on in metals and len(metals) == 2:      # via moves to its other metal
                    on = metals[1 - metals.index(on)]
                    width = widths.get(on, width)
            i += 1
    return rects


def routing(text, name, vias, widths, layer):
    """[(rect, net)] on layer from NETS or SPECIALNETS"""
    shapes = []
    for entry in entries(text, name):
        tokens = re.findall(r"\(|\)|[^\s()]+", entry)
        rects = net_shapes(tokens, name == "SPECIALNETS", vias, widths, layer)
        shapes += [(r, entry.split(None, 1)[0]) for r in rects]
    return shapes


def port_shapes(text, layer):
    """the block's own pins"""
    shapes = []
    for entry in entries(text, "PINS"):
        place = re.search(r"\+ (?:PLACED|FIXED|COVER) \( (-?\d+) (-?\d+) \) (\S+)", entry)
        for r in re.findall(rf"LAYER {layer} (?:MASK \d+ )?\( (-?\d+) (-?\d+) \) \( (-?\d+) (-?\d+) \)", entry):
            if place:
                shapes.append((transform(tuple(map(int, r)), place[3], (int(place[1]), int(place[2]))), FIXED))
    return shapes


def pin_nets(text):
    """{(instance, pin): net}"""
    nets = {}
    for entry in entries(text, "NETS"):
        net, head = entry.split(None, 1)[0], entry.split("+", 1)[0]
        nets.update({inst_pin: net for inst_pin in re.findall(r"\( (\S+) (\S+) \)", head)})
    return nets


def cell_shapes(text, macros, nets):
    """pins and obstructions of every placed cell, each pin owned by its net in nets"""
    shapes = []
    placed = r"- (\S+) (\S+) .*?\+ (?:PLACED|FIXED) \( (-?\d+) (-?\d+) \) (\S+)"
    for name, macro, x, y, orient in re.findall(placed, section(text, "COMPONENTS")):
        if macro in macros:
            size, rects = macros[macro]
            shapes += [(transform(r, orient, (int(x), int(y)), size), nets.get((name, pin), FIXED)) for r, pin in rects]
    return shapes


def read_def(path, lefs, layer):
    """(dbu, [(rect, owner)]) on layer, a cell pin's owner is its net"""
    text = Path(path).read_text()
    dbu = int(re.search(r"UNITS DISTANCE MICRONS (\d+)", text)[1])
    vias, macros, widths = read_lefs(lefs, dbu, layer)
    vias.update(def_vias(text))
    shapes = routing(text, "NETS", vias, widths, layer)
    shapes += [(r, FIXED) for r, _ in routing(text, "SPECIALNETS", vias, widths, layer)]
    shapes += port_shapes(text, layer)
    shapes += cell_shapes(text, macros, pin_nets(text))
    return dbu, shapes


class Rows:
    """merged x intervals per y band"""

    def __init__(self, shapes):
        self.bands = defaultdict(list)
        for (x0, y0, x1, y1), owner in shapes:
            self.bands[(y0, y1)].append([x0, x1, owner])
        for band in self.bands:
            self.bands[band] = self.merge(self.bands[band])

    @staticmethod
    def merge(items):
        out = []
        for x0, x1, owner in sorted(items):
            if out and x0 <= out[-1][1]:
                last = out[-1]
                last[1] = max(last[1], x1)
                if last[2] != owner:
                    last[2] = FIXED if FIXED in (last[2], owner) else "?"
            else:
                out.append([x0, x1, owner])
        return out

    def add(self, band, x0, x1, owner):
        self.bands[band] = self.merge(self.bands[band] + [[x0, x1, owner]])

    def near(self, band, reach):
        """bands within reach"""
        return [b for b in self.bands if b != band and max(b[0] - band[1], band[0] - b[1]) < reach]

    def around(self, band, x0, x1):
        """band intervals reaching [x0, x1]"""
        return [i for i in self.bands[band] if i[0] <= x1 and x0 <= i[1]]


def args(doc):
    """DEF LEF... [--tcl OUT]"""
    parser = argparse.ArgumentParser(description=doc)
    parser.add_argument("def_file")
    parser.add_argument("lefs", nargs="+")
    parser.add_argument("--tcl", help="write the patches as wire_patch lines for route_fix.tcl")
    return parser.parse_args()


def write_patches(path, layer, patches):
    """wire_patch lines for route_fix.tcl"""
    with open(path, "w") as out:
        for net, (y0, y1), x0, x1 in patches:
            out.write(f"wire_patch {layer} {{{net}}} {x0} {y0} {x1} {y1}\n")
