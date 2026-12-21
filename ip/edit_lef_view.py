#!/usr/bin/env python3
"""Move macro pins between edges in a LEF.  Usage: lef_pins.py [in.lef] [-o outdir]"""
import argparse
import re
from pathlib import Path

# Edit these
SCRIPT_DIR = Path(__file__).resolve().parent
SOURCE_DIR = SCRIPT_DIR / "lef"        # read only
LEF_PATH = SOURCE_DIR / "sram_sp_128x64__clk_n_rd_e.lef"
OUT_DIR = SCRIPT_DIR.parent / "build/lef_views"
# view name -> {pin or bus name: north | south | east | west}
VIEWS = {
    "clk_n_rd_e": {"clk": "north", "rd_out": "east"}
}
# signal pin layer and track grid (um); check against your tracks
VERT  = dict(layer="M5", offset=0.012, pitch=0.048, width=0.024)  # north/south
HORIZ = dict(layer="M4", offset=0.012, pitch=0.048, width=0.024)  # east/west
DEPTH = 0.024       # signal pin reach into the macro
PWR_WIDTH = 0.096   # VDD/VSS strap width on an edge
PWR_INSET = 0.048   # strap inset from the corners

SIDES = ("north", "south", "east", "west")
PIN_RE = re.compile(r"^[ \t]*PIN (\S+)[ \t]*\n.*?^[ \t]*END \1[ \t]*\n", re.M | re.S)
PORT_RE = re.compile(r"^[ \t]*PORT\b.*?^[ \t]*END[ \t]*\n", re.M | re.S)
RECT_RE = re.compile(r"RECT\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)")
POWER_RE = re.compile(r"USE (POWER|GROUND)")


def is_ns(side):
    return side in ("north", "south")


def rects(text):
    return [tuple(map(float, r)) for r in RECT_RE.findall(text)]


def parse_pin(block, W, H):
    x0, y0, x1, y1 = rects(block)[0]
    dist = {"west": x0, "east": W - x1, "south": y0, "north": H - y1}
    return dict(
        power=bool(POWER_RE.search(block)),
        layer=re.search(r"LAYER (\S+)", block)[1],
        side=min(dist, key=dist.get),
        centre={"x": (x0 + x1) / 2, "y": (y0 + y1) / 2},
    )


def port(layer, r):
    return (f"    PORT\n      LAYER {layer} ;\n"
            f"      RECT {r[0]:.3f} {r[1]:.3f} {r[2]:.3f} {r[3]:.3f} ;\n    END\n")


def signal_rect(side, c, width, W, H):
    a, b = c - width / 2, c + width / 2
    return {"west": (0, a, DEPTH, b), "east": (W - DEPTH, a, W, b),
            "south": (a, 0, b, DEPTH), "north": (a, H - DEPTH, b, H)}[side]


def power_rect(side, W, H):
    """One strap along the whole edge."""
    end = H if is_ns(side) else W
    lo = 0 if side in ("south", "west") else end - PWR_WIDTH
    hi = lo + PWR_WIDTH
    if is_ns(side):
        return (PWR_INSET, lo, W - PWR_INSET, hi)
    return (lo, PWR_INSET, hi, H - PWR_INSET)


def nearest_free_track(cfg, length, want, taken):
    offset, pitch = cfg["offset"], cfg["pitch"]
    last = int((length - offset) / pitch)
    free = [c for c in (offset + i * pitch for i in range(1, last))
            if all(abs(c - t) >= pitch - 1e-6 for t in taken)]
    return min(free, key=lambda v: abs(v - want)) if free else None


def check_power_shorts(text):
    shapes = []  # (net, layer, rect)
    for m in PIN_RE.finditer(text):
        if POWER_RE.search(m[0]):
            for chunk in m[0].split("LAYER ")[1:]:
                shapes += [(m[1], chunk.split()[0], r) for r in rects(chunk)]
    for i, (n, la, a) in enumerate(shapes):
        for k, lb, b in shapes[i + 1:]:
            if n != k and la == lb and a[0] < b[2] and b[0] < a[2] and a[1] < b[3] and b[1] < a[3]:
                raise SystemExit(f"SHORT: {n} overlaps {k} on {la} at {a} / {b}")


def retarget(text, moves):
    W, H = map(float, re.search(r"SIZE\s+(\S+)\s+BY\s+(\S+)", text).groups())
    pins = {m[1]: parse_pin(m[0], W, H) for m in PIN_RE.finditer(text)}

    target = {}
    for key, side in moves.items():
        if side not in SIDES:
            raise SystemExit(f"bad side '{side}' for {key}")
        hits = [n for n in pins if n == key or n.split("[")[0] == key]
        if not hits:
            raise SystemExit(f"no pin or bus named '{key}'")
        target.update(dict.fromkeys(hits, side))

    used = {}  # (side, layer) -> centres of signal pins that stay put
    for n, p in pins.items():
        if n not in target and not p["power"]:
            along = "x" if is_ns(p["side"]) else "y"
            used.setdefault((p["side"], p["layer"]), []).append(p["centre"][along])

    new = {}
    for n, side in target.items():
        p = pins[n]
        ns = is_ns(side)
        if p["power"]:
            # strap layer runs parallel to the edge
            layer = (HORIZ if ns else VERT)["layer"]
            print(f"  WARNING: {n} is now ONE strap on {side}; check your macro PDN")
            new[n] = port(layer, power_rect(side, W, H))
            continue
        cfg, along, length = (VERT, "x", W) if ns else (HORIZ, "y", H)
        # W<->E or N<->S keeps position, otherwise aim for mid-edge
        want = p["centre"][along] if is_ns(p["side"]) == ns else length / 2
        taken = used.setdefault((side, cfg["layer"]), [])
        c = nearest_free_track(cfg, length, want, taken)
        if c is None:
            raise SystemExit(f"no free track on {side} for {n}")
        taken.append(c)
        new[n] = port(cfg["layer"], signal_rect(side, c, cfg["width"], W, H))

    def sub(m):
        if m[1] not in new:
            return m[0]
        body = PORT_RE.sub("", m[0])  # drop all old PORTs
        end = body.rstrip().rfind("\n") + 1
        return body[:end] + new[m[1]] + body[end:]

    out = PIN_RE.sub(sub, text)
    check_power_shorts(out)
    return out, len(new)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("lef", type=Path, nargs="?", default=LEF_PATH)
    ap.add_argument("-o", "--outdir", type=Path, default=OUT_DIR)
    args = ap.parse_args()
    lef_path = args.lef.expanduser().resolve()
    source_dir = SOURCE_DIR.resolve()
    out_dir = args.outdir.expanduser().resolve()
    if out_dir == source_dir or source_dir in out_dir.parents:
        raise SystemExit(f"refusing to write generated views inside source directory {source_dir}")
    src = lef_path.read_text()
    if len(re.findall(r"^\s*MACRO \S+\s*$", src, re.M)) != 1:
        raise SystemExit("expects exactly one MACRO per LEF")
    out_dir.mkdir(parents=True, exist_ok=True)
    for view, moves in VIEWS.items():
        out_text, count = retarget(src, moves)
        out = out_dir / f"{lef_path.stem}__{view}.lef"
        if out.resolve() == lef_path:
            raise SystemExit(f"refusing to overwrite input {lef_path}")
        out.write_text(out_text)
        print(f"{out}: moved {count} pins")


if __name__ == "__main__":
    main()
