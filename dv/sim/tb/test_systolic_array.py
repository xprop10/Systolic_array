import random
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge
from helpers.array_model import gemm, random_matrix
from helpers.generic import pack_lanes, unpack_lanes
from helpers.params import P

DW, LAT = P["DW"], P["total_lat"]


class ArrayDriver:
    def __init__(self, dut, n: int, acc_w: int):
        self.dut, self.n, self.acc_w = dut, n, acc_w
        self.banks = [None, None]      # weights currently in each bank
        self.fed = []                  # per advance: (expected row, tag) or None
        self.checked = 0

    async def cycle(self, row=None, sel=0, advance=True, w_row=None, w_sel=0):
        """One clock: optionally feed a row (with its bank), advance, shift a weight row."""
        d = self.dut
        await FallingEdge(d.i_clk)
        d.i_a_advance.value = int(advance)
        d.i_tile_advance.value = int(advance)
        d.i_a_sel.value = sel
        d.i_a_data.value = pack_lanes(row, DW) if row is not None else 0
        d.i_w_load.value = int(w_row is not None) << w_sel
        d.i_w_sel.value = w_sel
        d.i_w_data.value = pack_lanes(w_row, DW) if w_row is not None else 0
        if advance:
            exp = None
            if row is not None:
                assert self.banks[sel] is not None, "feeding a row for an empty bank"
                exp = gemm([row], self.banks[sel], self.acc_w)[0]
            self.fed.append(exp)
        await RisingEdge(d.i_clk)
        await ReadOnly()
        if advance and len(self.fed) >= LAT and self.fed[-LAT] is not None:
            got = unpack_lanes(d.o_c_data, self.n, self.acc_w)
            assert got == self.fed[-LAT], f"advance {len(self.fed) - 1}\n exp {self.fed[-LAT]}\n got {got}"
            self.checked += 1

    async def load(self, bank: int, weights, rows=(), sel=0):
        """Load a bank in N cycles while (optionally) feeding rows of the other bank."""
        rows = list(rows)
        # Shift top-to-bottom: earliest row reaches the bottom PE row.
        for k, w_row in enumerate(reversed(weights)):
            await self.cycle(rows[k] if k < len(rows) else None, sel, advance=k < len(rows), w_row=w_row, w_sel=bank)
        self.banks[bank] = weights

    async def drain(self):
        for _ in range(LAT):
            await self.cycle()


@cocotb.test()
async def two_banks_back_to_back(dut):
    n = len(dut.i_a_data) // DW
    acc_w = len(dut.o_c_data) // n
    assert (n, acc_w) == (P["N"], P["ACC_W"]), "DUT geometry does not match array_pkg"
    dut._log.info(f"N={n} tile={P['tile']} latency={LAT}")

    cocotb.start_soon(Clock(dut.i_clk, 10, unit="ns").start())
    for sig in (dut.i_w_load, dut.i_w_sel, dut.i_w_data, dut.i_a_advance, dut.i_tile_advance, dut.i_a_sel, dut.i_a_data):
        sig.value = 0
    rng = random.Random(0x5A)
    drv = ArrayDriver(dut, n, acc_w)

    # both banks, then rows of either bank interleaved at random, back to back
    await drv.load(0, random_matrix(rng, n, n))
    await drv.load(1, random_matrix(rng, n, n))
    for row in random_matrix(rng, 3 * n, n):
        await drv.cycle(row, sel=rng.randint(0, 1))

    # reload bank 1 while bank-0 rows stream through, then switch to it. 2n bank-0 rows
    # first: a bank-1 row is done with the PEs 2n-1 advances after it enters.
    for row in random_matrix(rng, 2 * n, n):
        await drv.cycle(row, sel=0)
    await drv.load(1, random_matrix(rng, n, n), rows=random_matrix(rng, n, n), sel=0)
    for row in random_matrix(rng, n, n):
        await drv.cycle(row, sel=1)

    # stalls: random gaps in advance (the whole pipeline must freeze), bubbles, single rows
    for row in random_matrix(rng, 4 * n, n):
        if rng.random() < 0.3:
            await drv.cycle(advance=False)
        await drv.cycle(row if rng.random() < 0.8 else None, sel=rng.randint(0, 1))
    await drv.drain()

    # all-extreme operands: largest-magnitude accumulation
    await drv.load(0, [[-128] * n for _ in range(n)])
    await drv.load(1, [[127] * n for _ in range(n)])
    for row, sel in (([-128] * n, 0), ([127] * n, 0), ([-128] * n, 1), ([-127] * n, 1)):
        await drv.cycle(row, sel)
    await drv.drain()
    assert drv.checked >= 9 * n, f"only {drv.checked} rows checked"
