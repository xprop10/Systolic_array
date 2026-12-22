#!/usr/bin/env python3
"""v1_fix.py DEF LEF... [--tcl OUT]: M2 run 1 nm past bare V1 cuts in diagonal pairs (V1.S.4)"""
from def_shapes import FIXED, Rows, args, read_def, write_patches

PITCH = 36        # M1/M2 track pitch
WIRE = 9          # half an M2 wire
CAP = 6           # deck counts over 5 nm as a cap
TIP = 31          # M2.S.4-5
CORNER = 9        # M2.S.6


def track(y):
    """M2 band of the track at y"""
    return (y - WIRE, y + WIRE)


def centre(rect):
    return ((rect[0] + rect[2]) // 2, (rect[1] + rect[3]) // 2)


def cap(rows, rect, side):
    """M2 past the cut on side (+1 right, -1 left)"""
    x0, _, x1, _ = rect
    wire = next(i for i in rows.around(track(centre(rect)[1]), x0, x1) if i[0] <= x0 and x1 <= i[1])
    return wire[1] - x1 if side > 0 else x0 - wire[0]


def pairs(rows, cuts):
    """diagonal pairs with a bare cut"""
    found = []
    for (x, y), a in cuts.items():
        for dy in (-PITCH, PITCH):
            b = cuts.get((x + PITCH, y + dy))
            if b:
                bare = [(cut, side) for cut, side in ((a, 1), (b, -1)) if cap(rows, cut[1], side) < CAP]
                if bare:
                    found.append(bare)
    return found


def room(rows, y, side, end):
    """room ahead on the track and beside it"""
    for dy, reach in ((0, TIP), (-PITCH, CORNER), (PITCH, CORNER)):
        for x0, x1, _ in rows.bands.get(track(y + dy), []):
            if 0 <= (x0 - end if side > 0 else end - x1) < reach:
                return False
    return True


def main():
    opts = args(__doc__)
    dbu, wires = read_def(opts.def_file, opts.lefs, "M2")
    rows = Rows(wires)
    cuts = {centre(r): (net, r) for r, net in read_def(opts.def_file, opts.lefs, "V1")[1] if net is not FIXED}
    before = pairs(rows, cuts)
    patches = []
    for (net, rect), side in sorted({end for pair in before for end in pair}):
        x, y = centre(rect)
        end = (rect[2] if side > 0 else rect[0]) + side * CAP
        if room(rows, y, side, end):
            x0, x1 = sorted((x, end))
            rows.add(track(y), x0, x1, net)
            patches.append((net, track(y), x0, x1))
    after = pairs(rows, cuts)
    print(f"v1_fix: {len(cuts)} V1 cuts, pairs before {len(before)}, {len(patches)} patches, after {len(after)}")
    for (net, rect), _ in (end for pair in after for end in pair):
        x, y = centre(rect)
        print(f"  left {net} at x {x / dbu:.3f} y {y / dbu:.3f}: no room on its M2 track")
    if opts.tcl:
        write_patches(opts.tcl, "M2", patches)


if __name__ == "__main__":
    main()
