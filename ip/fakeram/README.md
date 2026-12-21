# ASAP7 SRAMs

These are the two views loaded by `new_b4_plac`. Each bank is 64 × 128 bits.

| Banks | Model prefix | Custom LEF in ../lef | Read pins |
|---|---|---|---|
| Activation 0–3 | sram_sp_128x64 | sram_sp_128x64__clk_n_rd_e.lef | east |
| Weight 4–5 and result 6–7 | sram_sp_128x64_b4 | sram_sp_128x64_b4.lef | south |

Use .v for simulation, .bb.v for synthesis and .lib for timing.
The B4 shape models folded banks. These are physical exploration views
without SRAM GDS. Run ../edit_lef_view.py to experiment under build/lef_views.
