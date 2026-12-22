"""Scoreboard the stream bridge against independent synchronous SRAM banks."""
from collections import deque
import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, ReadOnly, Timer

# Banks the port may write and read (run.py passes the parameters in the environment).
WR_MASK = int(os.environ.get("WR_MASK", 0xFF))
RD_MASK = int(os.environ.get("RD_MASK", 0xFF))


def writable(row):
    return WR_MASK >> (row // 64) & 1


def readable(row):
    return RD_MASK >> (row // 64) & 1


@cocotb.test()
async def randomized_banks(dut):
    rng = random.Random(3817)
    cocotb.start_soon(Clock(dut.i_clk, 10, unit="ns").start())
    dut.i_rstn.value = 0
    dut.s_axis_tvalid.value = 0
    dut.m_axis_tready.value = 0
    dut.i_rd_data.value = 0
    dut.i_rd_block.value = 0
    dut.i_wr_block.value = 0
    await RisingEdge(dut.i_clk)
    await FallingEdge(dut.i_clk)
    dut.i_rstn.value = 1
    memory = {}
    expected = {}
    # readable rows the port cannot write hold what other writers left there
    backing = {row: rng.getrandbits(128) for row in range(512) if readable(row) and not writable(row)}
    errors = seen = 0
    data = 0
    stall = None
    responses = deque()
    stream = deque()
    for start in range(0, 512, 32):
        stream.append((start*16, 0))
        for i in range(32):
            lo, hi = rng.getrandbits(64), rng.getrandbits(64)
            stream.extend([(lo, 0), (hi, int(i == 31))])
            if writable(start+i):
                expected[start+i] = lo | hi << 64
            else:
                errors += 1
    for _ in range(80):
        n = rng.randrange(1, 65)
        start = rng.randrange(513-n)
        stream.append((start*16 | ((n-1) << 32), 1))
        if not RD_MASK:
            errors += 1                     # dropped, no response
            continue
        for i in range(n):
            row = start+i
            value = expected.get(row, backing.get(row)) if readable(row) else 0
            errors += not readable(row)
            responses.extend([(value & (2**64-1), 0), (value >> 64, int(i == n-1))])
    valid = False
    quiet = 0
    for _ in range(40000):
        valid = valid or (bool(stream) and rng.random() < .76)
        ready = rng.random() < .6
        wb, rb = rng.getrandbits(8), rng.getrandbits(8)
        dut.s_axis_tvalid.value = int(valid)
        dut.s_axis_tdata.value, dut.s_axis_tlast.value = stream[0] if valid else (0, 0)
        dut.m_axis_tready.value = int(ready)
        dut.i_wr_block.value, dut.i_rd_block.value = wb, rb
        dut.i_rd_data.value = data
        await ReadOnly()
        if valid and dut.s_axis_tready.value:
            stream.popleft()
            valid = False
        beat = (int(dut.m_axis_tdata.value), int(dut.m_axis_tlast.value)) if dut.m_axis_tvalid.value else None
        if stall is not None:
            assert beat == stall
        stall = beat if not ready else None
        if beat is not None and ready:
            assert beat == responses.popleft()
        seen += int(dut.o_addr_err.value)
        wr, rd = int(dut.o_wr_sel.value), int(dut.o_rd_sel.value)
        assert not (wr & wb or rd & rb or wr & rd)
        assert not (wr & ~WR_MASK or rd & ~RD_MASK or int(dut.o_wr_pend.value) & ~WR_MASK)
        assert wr.bit_count() <= 1 and rd.bit_count() <= 1
        if wr:
            address = 64*(wr.bit_length()-1) + int(dut.o_wr_row.value)
            assert address not in memory
            memory[address] = int(dut.o_wr_data.value)
            assert memory[address] == expected[address]
        data = rng.getrandbits(1024)
        if rd:
            bank = rd.bit_length()-1
            row = bank*64 + int(dut.o_rd_row.value)
            value = memory[row] if writable(row) else backing[row]
            mask = ((1 << 128)-1) << (128*bank)
            data = (data & ~mask) | (value << (128*bank))
        await FallingEdge(dut.i_clk)
        if not stream and not responses:
            quiet += 1
            if quiet == 8:
                assert memory == expected
                # error events can merge in a cycle, so only bound them
                dut._log.info(f"WR_MASK={WR_MASK:#04x} RD_MASK={RD_MASK:#04x}: {errors} bad requests, "
                              f"addr_err in {seen} cycles")
                assert (seen > 0) == (errors > 0) and seen <= errors, (seen, errors)
                return
    raise AssertionError("stream bridge did not drain")


@cocotb.test()
async def read_credits(dut):
    """Fill both slots, stall, then drain a burst at one beat per cycle."""
    if not RD_MASK & 1:
        dut._log.info("bank 0 is not readable on this port")
        return
    cocotb.start_soon(Clock(dut.i_clk, 10, unit="ns").start())
    dut.i_rstn.value = 0
    dut.s_axis_tvalid.value = 0
    dut.s_axis_tlast.value = 1
    dut.s_axis_tdata.value = 3 << 32  # four rows at address zero
    dut.m_axis_tready.value = 0
    dut.i_rd_data.value = 0
    dut.i_rd_block.value = 0
    dut.i_wr_block.value = 0
    await RisingEdge(dut.i_clk)
    await FallingEdge(dut.i_clk)
    dut.i_rstn.value = 1
    requests = beats = 0
    data = 0
    for cycle in range(20):
        dut.s_axis_tvalid.value = int(cycle == 0)
        dut.i_rd_data.value = data
        # Toggling READY between edges must never change the SRAM grant.
        dut.m_axis_tready.value = 0
        await Timer(1, unit="ns")
        grant = int(dut.o_rd_sel.value)
        dut.m_axis_tready.value = 1
        await Timer(1, unit="ns")
        assert int(dut.o_rd_sel.value) == grant
        dut.m_axis_tready.value = int(cycle >= 10)
        await ReadOnly()
        if grant:
            assert grant == 1 and int(dut.o_rd_row.value) == requests
            data = (2*requests + 1) << 64 | (2*requests)
            requests += 1
        if cycle == 9:
            assert requests == 2
        if 10 <= cycle < 18:
            assert dut.m_axis_tvalid.value
            assert int(dut.m_axis_tdata.value) == beats
            assert int(dut.m_axis_tlast.value) == (beats == 7)
            beats += 1
        if cycle >= 18:
            assert not dut.m_axis_tvalid.value
        await FallingEdge(dut.i_clk)
    assert requests == 4 and beats == 8
