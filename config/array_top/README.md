# array_top

This configuration builds `tpu_die`, the smallest array so far. Start a run under a new name:

```sh
pd -d array_top run NAME finish
```

The final layout, `tpu_die_eco`, is that run plus one more step. `tpu_die` missed hold by 9.7 ps after routing, so its routed
layout was copied and given hold buffers. To repeat that step on a new run:

```sh
orfs-macros/eco_copy.sh NAME NAME_eco
pd -d array_top -v NAME_eco tcl eco_base orfs-macros/hold_eco.tcl
pd -d array_top run NAME_eco finish
```

## Files

| Path | What it does |
|---|---|
| `config.mk` | Every setting, in flow order |
| `constraint.sdc` | Clock, IO timing and exceptions |
| `rules.json` | Limits for `pd metrics --check` |
| `fp.toml` | Search ranges for `pd explore` |
| `synth/clkgate.v` | Maps inferred clock gates to ASAP7 cells |
| `synth/sram_early.awk` | Gives the weight and result SRAMs an earlier clock |
| `synth/netlist_cache.mk` | Shares one mapped netlist between runs |
| `floorplan/macros.tcl` | Position of every tile and SRAM |
| `floorplan/channels.tcl` | Soft blockages between tiles, called by `macros.tcl` |
| `floorplan/pins.tcl` | Position of all 310 pins |
| `floorplan/power_grid.tcl` | Power straps and macro connections |
| `floorplan/post_floorplan.tcl` | Runs `flop_vt.tcl`, then the partition |
| `floorplan/flop_vt.tcl` | Moves flops that drive flops to RVT, which helps hold |
| `place/seed_cells.txt` | Starting position of every cell |
| `place/place_regions.tcl` | Holds requant and the scheduler in boxes during global placement |
| `place/release_regions.tcl` | Drops the boxes before buffers are added |
| `place/partition.mk`, `partition.tcl` | TritonPart settings, and the partition itself |
| `place/cluster_cells.tcl` | Clusters cells by partition, only for another floorplan |
| `timing/tile_timing.tcl` | Reports the links between tiles after CTS |
| `timing/grt_repair.tcl` | Repairs slew and hold again after global route |

`fp.toml` and `rules.json` stay next to `config.mk` because `pd` looks for them there.

## Floorplan

The die is 214.866 × 180.360 µm. Banks 0–3 hold activations on the east side, banks 4–5 hold weights
above the tiles, and banks 6–7 hold results below them. Pins sit on the edge their data crosses:
activations east, weights and the clock north, results south, APB and reset west.

The macro positions, starting cells and region boxes belong together. If the die changes, all of them
need new values. Move macros sideways in steps of 2.16 µm so that the tiles stay on the M5 straps, and
check the power vias of the weight SRAMs after moving them vertically.

## Placement regions

| Setting | Holds | Box, µm |
|---|---|---|
| `REQUANT_REGION` | `u_requant` | 2.052 12.69 to 180 41.4 |
| `SCHED_REGION` | `u_scheduler`, except the long `o_rq` wires' registers | 44 163.62 to 122 167.4 |

The size of a box sets its density. `PLACE_DENSITY` covers everything else. An empty value turns a
region off.

## Timing margins

Repair aims for a different margin at each stage. Placement keeps 120 ps of spare setup and repairs no
hold, because the clocks are still ideal. CTS and global route keep 30 ps of setup: ORFS doesn't add a
hold buffer to a path with less setup slack than this margin. Hold aims for 0 ps at CTS and 6 ps at
global route, and `grt_repair.tcl` then aims for 12 ps.

## Netlist cache

Mapped netlists live in `build/pd/.netlists/array_top/`. The key covers the contents of the RTL and
mapping files, the defines and the synthesis settings. Comments, blank lines and file locations don't
count, so editing a comment doesn't start a new synthesis. Raise `SYNTH_REV` after a tool or library
update.

## Results

`tpu_die` alone ends at +21.9 ps setup and −9.7 ps hold. After the hold step, `tpu_die_eco` ends at +22.8 ps setup and
+8.5 ps hold. `final/README.md` has the full results and what is still open.

`ARRAY_CAPTURE=1` adds a falling and rising capture pair and one cycle of array latency. Use a
separate run name, and pass the setting to every command for that run.
