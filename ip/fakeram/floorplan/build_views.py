"""Generate horizontal 128x64 FakeRAMs with north writes and south reads."""
import json
import os
from pathlib import Path
import re
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(Path(os.environ.get("FAKERAM_HOME", "~/eda/FakeRAM2.0")).expanduser()))
sys.path.insert(0, str(HERE.parents[1]))
from utils.class_process import Process
from utils.class_memory import Memory
from utils.create_lib import create_lib
from utils.create_verilog import create_verilog
from edit_lef_view import PIN_RE, PORT_RE, edge_rect, port, check_power_shorts

# Stock FakeRAM puts all signals on one short edge. Reuse its 128-bit pin
# declarations, but rebuild geometry for the actual folded dimensions.
BASE = "sram_sp_128x64"
TEMPLATE = HERE.parent / "generated" / BASE / BASE
PITCH = 0.048
WIDTH = 0.024


def layout(mem):
    w, h = mem.width_um, mem.height_um
    text = TEMPLATE.with_suffix(".lef").read_text().replace(BASE, mem.name)
    text = re.sub(r"PROPERTY banks \d+", f"PROPERTY banks {mem.num_banks}", text)
    text = re.sub(r"SIZE .*? ;", f"SIZE {w:.3f} BY {h:.3f} ;", text)
    text = re.sub(r"RECT 0 0 .*? ;", f"RECT 0 0 {w:.3f} {h:.3f} ;", text)
    groups = {"wd_in": ("north", 0, 128), "rd_out": ("south", 0, 128),
              "w_mask_in": ("north", 128, 128), "addr_in": ("east", 0, 6),
              "we_in": ("east", 6, 1), "ce_in": ("east", 7, 1), "clk": ("east", 10, 1)}
    # Interleave mask and data. Leave the read bus on the same x tracks as data.
    stride = int((w - 0.96) / (128 * PITCH))
    if stride < 4 or h < 1.2:
        raise ValueError("Insufficient edge tracks")

    def replace(match):
        name, block = match[1], match[0]
        if name in ("VDD", "VSS"):
            # Same M4 pitch as the stock generator. Leave access on both sides.
            y = 0.048 if name == "VSS" else 0.432
            shapes = "    PORT\n      LAYER M4 ;\n"
            while y + 0.048 <= h + 1e-6:
                shapes += f"      RECT 0.096 {y-0.048:.3f} {w-0.096:.3f} {y+0.048:.3f} ;\n"
                y += 0.768
            return PORT_RE.sub(shapes + "    END\n", block)
        bus, _, bit = name.partition("[")
        side, start, count = groups[bus]
        index = int(bit.rstrip("]") or 0)
        if index >= count:
            raise ValueError(name)
        if side == "east":
            track = round(h / (2 * PITCH)) - 5 + start + index
            layer = "M4"
        else:
            track = round(w / (2 * PITCH)) - 64 * stride + index * stride
            if bus == "w_mask_in":
                track += stride // 2
            layer = "M5"
        rect = edge_rect(side, 0.012 + track * PITCH, WIDTH, WIDTH, w, h)
        return PORT_RE.sub(port(layer, rect), block)

    text = PIN_RE.sub(replace, text)
    check_power_shorts(text)
    return text


if __name__ == "__main__":
    cfg = json.loads("\n".join(line for line in (HERE / "asap7.cfg").read_text().splitlines()
                               if not line.lstrip().startswith("#")))
    for spec in cfg["srams"]:
        if (spec["width"], spec["depth"]) != (128, 64):
            raise ValueError("The template is for 128-bit, 64-row buffers only")
        mem = Memory(Process(cfg), spec, str(HERE))
        out = Path(mem.results_dir) / mem.name
        out.with_suffix(".lef").write_text(layout(mem))
        out.with_suffix(".bb.v").write_text(TEMPLATE.with_suffix(".bb.v").read_text().replace(BASE, mem.name))
        create_lib(mem)
        create_verilog(mem)
