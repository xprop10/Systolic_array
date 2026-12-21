import random
import cocotb
from cocotb.triggers import Timer
from helpers.array_model import INT8_CORNERS
from helpers.generic import pack_lanes, pulse_clock, read_signed, unpack_lanes, wrap_signed, write_signed

def write_psum(signal, value: int, acc_w: int, rng: random.Random):
    s = rng.getrandbits(acc_w)
    signal.value = pack_lanes([s, value - s], acc_w)

def read_psum(signal, acc_w: int) -> int:
    return wrap_signed(sum(unpack_lanes(signal, 2, acc_w)), acc_w)

async def load_bank(dut, bank: int, w: int, dw: int):
    dut.i_w_sel.value = bank
    write_signed(dut.i_w, w, dw)
    await pulse_clock(dut.i_clk_w1 if bank else dut.i_clk_w0)

@cocotb.test()
async def mac_two_banks(dut):
    dw, acc_w = len(dut.i_w), len(dut.i_psum) // 2
    psum_max, psum_min = (1 << (acc_w - 1)) - 1, -(1 << (acc_w - 1))
    rng = random.Random(0x5045)

    for sig in (dut.i_clk_w0, dut.i_clk_w1, dut.i_clk_adv, dut.i_w_sel, dut.i_w, dut.i_a, dut.i_a_sel, dut.i_psum):
        sig.value = 0
    await Timer(1, unit="ns")

    weights = list(INT8_CORNERS) + [rng.randint(-128, 127) for _ in range(16)]
    for w0, w1 in zip(weights, reversed(weights)):
        await load_bank(dut, 0, w0, dw)
        await load_bank(dut, 1, w1, dw)
        # o_w passes the bank selected for loading (the shift chain to the PE below)
        for sel, w in ((0, w0), (1, w1)):
            dut.i_w_sel.value = sel
            await Timer(1, unit="ns")
            assert read_signed(dut.o_w) == w, f"o_w with i_w_sel={sel}"

        stimulus = [(a, 0, sel) for a in INT8_CORNERS for sel in (0, 1)]
        stimulus += [(1, psum_max, 0), (127, psum_max, 1), (-1, psum_min, 0), (-128, psum_min, 1)]  # wraparound
        stimulus += [(rng.randint(-128, 127), rng.randint(psum_min, psum_max), rng.randint(0, 1)) for _ in range(24)]
        # i_a_sel runs one advance ahead of i_a: the first one goes in alone
        dut.i_a_sel.value = stimulus[0][2]
        await pulse_clock(dut.i_clk_adv)
        for (a, psum, sel), (_, _, ahead) in zip(stimulus, stimulus[1:] + [(0, 0, 0)]):
            write_signed(dut.i_a, a, dw)
            write_psum(dut.i_psum, psum, acc_w, rng)
            dut.i_a_sel.value = ahead
            await pulse_clock(dut.i_clk_adv)
            exp = wrap_signed(psum + a * (w1 if sel else w0), acc_w)
            assert read_psum(dut.o_psum, acc_w) == exp, f"w0={w0} w1={w1} a={a} psum={psum} sel={sel}"
            assert read_signed(dut.o_a) == a and int(dut.o_a_sel.value) == ahead
