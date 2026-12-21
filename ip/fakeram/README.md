# ASAP7 SRAM views

The array has eight independently addressed single-port buffers. Each stores
64 rows of 128 bits. B0–B3 always use the upright 128×64 with west writes,
east reads and a north clock. B4–B7 have three physical choices.

| SRAM_LAYOUT | Per weight or result buffer | Width × height in µm | Total macros |
| --- | --- | --- | ---: |
| split (default) | Two rotated 64×64, including 2.16 µm gap | 21 × 18.88 | 12 |
| b2 | One 128×64 with two internal banks | 33.264 × 10.368 | 8 |
| b4 | One 128×64 with four internal banks | 66.528 × 5.184 | 8 |

Start with b2 for shorter buses along the edge. Try b4 if the north and
south channels need more depth. Both use R0, M5 north writes and masks,
M5 south reads and M4 east control pins. The M4 supplies connect to M5.
The RTL ties write masks high. Bank folding changes geometry, keeping the
same capacity, address width, arbitration and one request per cycle.
Combining independent buffers in one single-port RAM would restrict concurrency.

From the project root, regenerate the folded LEF, Liberty, behavioral model
and synthesis blackbox using FakeRAM2.0 and the existing 128×64 template.

```sh
FAKERAM_HOME=~/eda/FakeRAM2.0 python3 ip/fakeram/floorplan/build_views.py
```

The wrapper reads `floorplan/asap7.cfg`. Stock FakeRAM puts every signal on
the short west edge and runs out of tracks on these shapes. The wrapper
uses its dimensions and models, then lays out pins on three edges.
The original `source/asap7.cfg` and upright views are independent.
FakeRAM gives estimated timing and abstract geometry, with no SRAM GDS.
