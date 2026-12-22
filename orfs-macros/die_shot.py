#!/usr/bin/env python3
"""die_shot.py GDS OUT.png [WIDTH]: every routing layer of a finished layout, no labels, WIDTH pixels wide

  source ~/eda/orfs/OpenROAD-flow-scripts/env.sh      for the klayout module
  python3 orfs-macros/die_shot.py build/pd/results/asap7/array_top/tpu_die_eco/6_final.gds die_shot.png
"""
import sys

import klayout.lay as lay

BACKGROUND = "#0b0d12"
# asap7 gds layers m2 to m9, bottom first
LAYERS = {"20/0": 0x26364D, "30/0": 0x1F5E63, "40/0": 0x2F6FD0, "50/0": 0xD9713A,
          "60/0": 0x3FAE7A, "70/0": 0xD8B23E, "80/0": 0x9A5FC0, "90/0": 0xE8647C}


def open_layout(gds):
    view = lay.LayoutView()
    for name, value in (("background-color", BACKGROUND), ("grid-visible", "false"), ("text-visible", "false")):
        view.set_config(name, value)
    view.load_layout(gds, False)
    view.max_hier()
    view.clear_layers()
    return view


def add_layer(view, source, color):
    layer = lay.LayerProperties()
    layer.source = source + "@1"
    layer.fill_color = layer.frame_color = 0xFF000000 | color
    layer.dither_pattern = 0      # solid
    layer.width = 1
    view.insert_layer(view.end_layers(), layer)


def die_shot(gds, out, width):
    view = open_layout(gds)
    for source, color in LAYERS.items():
        add_layer(view, source, color)
    die = view.active_cellview().layout().top_cell().dbbox()
    view.save_image_with_options(out, width, int(width * die.height() / die.width()), 1, 2, 1.0, die, False)


if __name__ == "__main__":
    die_shot(sys.argv[1], sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 7200)
