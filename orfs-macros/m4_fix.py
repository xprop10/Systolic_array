#!/usr/bin/env python3
"""m4_fix.py DEF LEF... [--tcl OUT]: extend M4 line ends the router can't see (M4.S.5, M4.S.3)"""
from def_shapes import FIXED, Rows, args, read_def, write_patches

LAYER = "M4"
PITCH = 48        # M4 track pitch
OVERLAP = 44      # M4.S.5 min overlap
SIDE = 25         # M4.S.5 spacing
TIP = 40          # M4.S.2/S.3
REACH = 2         # M4.S.3 tracks
GROW = 48         # M4.S.3 growth
PATCH = 26        # shortest patch


def open_spans(rows, x, y0, y1):
    """open parts of [y0, y1] on line x (M4.S.3)"""
    covered = sorted((max(b[0] - GROW, y0), min(b[1] + GROW, y1)) for b, items in rows.bands.items()
                     if b[0] - GROW < y1 and b[1] + GROW > y0 and any(i0 < x < i1 for i0, i1, _ in items))
    spans, at = [], y0
    for c0, c1 in covered:
        if c0 > at:
            spans.append((at, c0))
        at = max(at, c1)
    return spans + [(at, y1)] if at < y1 else spans


def tips_face(rows, a, ia, b, ib):
    """facing tips under TIP apart (M4.S.3)"""
    (left, lb), (right, rb) = sorted(((ia, a), (ib, b)))
    x0, x1 = left[1], right[0]
    if not 0 <= x1 - x0 < TIP:
        return False
    for band, other in ((lb, rb), (rb, lb)):
        lo, hi = max(band[0], other[0] - GROW), min(band[1], other[1] + GROW)
        if lo < hi:
            for s0, s1 in open_spans(rows, x0 + 0.5, lo, hi):
                if any(max(s0, t0) < min(s1, t1) for t0, t1 in open_spans(rows, x1 - 0.5, lo, hi)):
                    return True
    return False


def problems(rows, bands=None):
    """M4.S.5, S.3 and S.2 pairs, only on bands if given"""
    found = []
    for a in (bands if bands is not None else list(rows.bands)):
        for b in rows.near(a, REACH * PITCH):
            if bands is None and b < a:
                continue
            gap = max(b[0] - a[1], a[0] - b[1])
            for ia in rows.bands[a]:
                for ib in rows.around(b, ia[0] - TIP, ia[1] + TIP):
                    side = min(ia[1], ib[1]) - max(ia[0], ib[0])
                    if 0 < gap < SIDE and 0 < side < OVERLAP:
                        found.append(("M4.S.5", a, tuple(ia), b, tuple(ib)))
                    elif gap >= 0 and -TIP < side <= 0 and tips_face(rows, a, ia, b, ib):
                        found.append(("M4.S.3", a, tuple(ia), b, tuple(ib)))
                    elif gap < 0 and -TIP < side <= 0:      # power pad off grid: same track
                        found.append(("M4.S.2", a, tuple(ia), b, tuple(ib)))
        for ia, ib in zip(rows.bands[a], rows.bands[a][1:]):
            if ib[0] - ia[1] < TIP:
                found.append(("M4.S.2", a, tuple(ia), a, tuple(ib)))
    return found


def shorts(rows, band, x0, x1, owner):
    """would [x0, x1] on band hit other metal"""
    for b in [band] + rows.near(band, 1):
        for i0, i1, o in rows.bands[b]:
            if o == owner and b == band:
                continue
            room = TIP if b[0] < band[1] and band[0] < b[1] else 0      # power pad off grid
            if x0 < i1 + room and i0 - room < x1:
                return True
    return False


def partners(found, band, item):
    """the other side of each pair with item"""
    return {(p[3], p[4]) if (p[1], p[2]) == (band, item) else (p[1], p[2])
            for p in found if (band, item) in ((p[1], p[2]), (p[3], p[4]))}


def plan(rows):
    """patches that clear pairs and add none"""
    patches = []
    for _ in range(4):
        todo = [p for p in problems(rows) if p[0] != "M4.S.2"]
        progress = False
        for kind, a, ia, b, ib in todo:
            if list(ia) not in rows.bands[a] or list(ib) not in rows.bands[b]:
                continue                                    # changed by an earlier patch
            for band, mine, other in sorted(((a, ia, ib), (b, ib, ia)), key=lambda t: t[1][2] is FIXED):
                patch = mine[2] not in (FIXED, "?") and grow(rows, band, mine, other)
                if patch:
                    patches.append(patch)
                    progress = True
                    break
        if not progress:
            break
    return patches


def grow(rows, band, mine, other):
    """shortest extension that clears mine, None if none"""
    for x0, x1 in candidates(mine, other):
        if shorts(rows, band, x0, x1, mine[2]):
            continue
        local = [band] + rows.near(band, REACH * PITCH)
        trial = Rows([])
        trial.bands = {k: [list(i) for i in rows.bands[k]] for k in [band] + rows.near(band, 4 * PITCH)}
        had = partners(problems(trial, local), band, mine)
        trial.add(band, x0, x1, mine[2])
        grown = next(tuple(i) for i in trial.bands[band] if i[0] <= x0 and x1 <= i[1])
        if partners(problems(trial, local), band, grown) < had:
            rows.add(band, x0, x1, mine[2])
            return (mine[2], band, x0, x1)
    return None


def candidates(mine, other):
    """extensions legal for both, shortest first"""
    m0, m1, _ = mine
    o0, o1, _ = other
    out = []
    if m1 < o1:                                     # grow right
        target = max(m0, o0) + OVERLAP if o1 - max(m0, o0) >= OVERLAP else o1
        if target > m1:
            out.append((max(m0, min(m1 - 12, target - PATCH)), target))
    if m0 > o0:                                     # grow left
        target = min(m1, o1) - OVERLAP if min(m1, o1) - o0 >= OVERLAP else o0
        if target < m0:
            out.append((target, min(m1, max(m0 + 12, target + PATCH))))
    return sorted(out, key=lambda c: c[1] - c[0])


def main():
    opts = args(__doc__)
    dbu, shapes = read_def(opts.def_file, opts.lefs, LAYER)
    rows = Rows(shapes)
    before = problems(rows)
    patches = plan(rows)
    after = problems(rows)
    count = lambda found: {k: sum(p[0] == k for p in found) for k in ("M4.S.5", "M4.S.3", "M4.S.2")}
    print(f"m4_fix: {len(shapes)} M4 shapes, pairs before {count(before)}, {len(patches)} patches, after {count(after)}")
    for kind, a, ia, b, ib in after:
        if kind != "M4.S.2":
            print(f"  left {kind} at x {max(ia[0], ib[0]) / dbu:.3f} y {a[1] / dbu:.3f}: {ia[2]} / {ib[2]}")
    if opts.tcl:
        write_patches(opts.tcl, LAYER, patches)


if __name__ == "__main__":
    main()
