# Systolic array

A 16 × 16 int8 matrix-multiply accelerator in SystemVerilog, laid out in ASAP7 (a 7 nm research process) with
OpenROAD. It has eight on-chip SRAM buffers, a four-job queue and an APB control port.

![Render of the final die](final/lithoview/tpu_die_eco_final.png)

## How it works

- **Array:** 16 copies of a hardened 4 × 4 tile. Each processing element has a radix-4 Booth multiplier and two weight
  registers, so the next weights load while the current ones are in use.
- **Buffers:** four SRAMs hold activations, two hold weights and two hold results.
- **Data flow:** activations enter from the east, weights from the north, and results leave at the south.
- **Requantizer:** scales the 20-bit sums back to int8, so results can feed the next layer.
- **Control:** software queues jobs over APB, and a scheduler runs them back to back.

## Final design

| | |
|---|---|
| Clock | 1.25 GHz |
| Peak throughput | 320 GMAC/s |
| Setup / hold slack | +22.8 ps / +8.5 ps |
| Die | 214.9 × 180.4 µm (0.039 mm²) |
| Utilization | 74.9% |
| Macros | 16 tiles, 8 SRAMs |
| Wire | 290 mm, outside the tiles |
| Power | about 111 mW, estimated at the fast corner |
| Router DRC and antenna violations | 0 |
| Gate-level simulation | 18 of 18 tests pass, one of which checks nothing at gate level |

![Metal layers M2 to M9](final/die_shot.png)

The design is finished: it meets timing at 1.25 GHz and passes the router's DRC. There is no LVS result, because ASAP7
comes without SRAM layouts and the buffers are timing models only. Full results are in [`final/`](final/README.md).

## Running it

```sh
make test      # cocotb tests on Verilator
make lint      # Verilator lint
make formal    # arithmetic equivalence proofs in Yosys
```

| Folder | What is in it |
|---|---|
| `rtl/` | The design |
| `dv/` | Simulation and formal checks |
| `config/` | Layout settings for OpenROAD-flow-scripts |
| `orfs-macros/` | Scripts for reports and post-route repair |
| `ip/` | SRAM models |
| `final/` | Pictures, metrics and layout of the final design |
| `data/` | Numbers from every layout run |

## License

[MIT](LICENSE). Files derived from the ASAP7 kit, such as `config/asap7/asap7_tech.lef`, keep their original license.
