# array_top, final layout

This folder holds the finished layout of the 16 × 16 int8 systolic array, from the run `tpu_die_eco`.
It meets timing at 1.25 GHz and passes logic checks. It is a study result and isn't ready for manufacture: see
[what is still open](#what-is-still-open).

![Every routing layer of the finished die](die_shot.png)

| File | What it is |
|---|---|
| `die_shot.png` | Metal layers M2 to M9, 7200 × 6043 pixels |
| `clock_tree.png` | Clock wires only, with the tiles and SRAMs outlined |
| `metrics.csv` | Every number on this page, with units |
| `clocks.csv` | Clock arrival at each block, tile and SRAM, at both corners |
| `layout/` | GDS, netlist and constraints, compressed |

## Results

| | |
|---|---|
| Clock | 800 ps target, 777 ps reachable |
| Setup slack | +22.84 ps |
| Hold slack | +8.49 ps |
| Die | 214.866 × 180.360 µm, 38,753 µm² |
| Utilization | 74.9% |
| Contents | 16 tiles of 4 × 4 PEs, 8 SRAMs, 6,713 registers outside the tiles |
| Wire | 289.9 mm |
| Power | about 111 mW at the fast corner, 71 mW at the slow corner |
| Router and antenna violations | 0 |

Power is the array's own logic (8.33 mW fast, 5.99 mW slow) plus 16 times the power of one tile, taken from the
tile's own run. The flow's report for the array shows only the first part, because the tile's released model carries no power data.

## Clock

One clock, `i_clk`, enters in the middle of the north edge. The control registers use the same clock through a gate that
opens when `i_pclken` is high, so there is no second clock to balance.

| Arrival after `i_clk` | Sinks | Slow corner, ps | Fast corner, ps |
|---|---|---|---|
| Registers | 6,713 | 387–472 | 216–272 |
| Tile clock pins | 48 | 291–366 | 171–208 |
| SRAM clock pins | 8 | 391–469 | 219–258 |

Registers see the clock within 84 ps of each other at the slow corner. The tiles get it earlier on purpose, because each tile
adds its own internal clock delay after the pin. The tree has 247 buffers and 479 clock gates over 14.8 mm of wire.

![Clock wires](clock_tree.png)

## What is still open

- **KLayout DRC is not clean.** 260 of the 265 rules were checked and left 21,297 markers. 16,861 of them are M8 and M9 width
  and spacing rules that the router's own rules don't cover, waived openly in `config/array_top/config.mk`. The other 4,436
  need repair: 4,164 on M4 and M5, 168 on M4 inside the tile and 104 in the power grid.
- **IR drop is not known.** The 4.3% reported leaves out the tiles' current, which is most of the total. It needs a rerun with
  power data for the tile.
- **LVS was not run**, and the SRAMs are timing models without layout. They show as empty areas in the die shot.
- **Gate-level simulation** passes 18 of 18 tests, but `stalled_write_head` ends in zero simulated time and so checks nothing.

## Opening the layout

```sh
gunzip -k final/layout/array_top.gds.gz
klayout -l orfs-macros/asap7_view.lyp final/layout/array_top.gds
```

The full run stays in `build/pd/results/asap7/array_top/tpu_die_eco`.
