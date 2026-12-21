# array_top integration: CSRs, host buffer port, job queue, requant, util
import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, Event, FallingEdge, ReadOnly, RisingEdge, Timer
from cocotb.utils import get_sim_time

from helpers.array_model import (
    BUF_ROWS, CSR_CTRL, CSR_EVENTS, CSR_JOB, CSR_RQ, CSR_STATUS, CTRL_IRQ_EN, EV_ADDR_ERR, EV_DONE,
    EV_OVERFLOW, HOST_ADDR_W, N, NBUFS, QUEUE, RQ_RESET, STATUS_BUSY, STATUS_FULL, W_SLOTS, Job, Rq,
    buf_addr, gemm_rq, pack_row, random_matrix, random_rq, status_jobs_done, status_queued, unpack_row,
)
from helpers.bfm import ApbMaster, HostPort

CLK_NS = 10
IO_DIV = int(os.environ.get("IO_DIV", 4))   # i_clk_io = i_clk / IO_DIV, edges aligned

def _has_rtl_hierarchy() -> bool:
    try:
        return cocotb.top.a_sel_oh is not None
    except AttributeError:          # flattened gate-level netlist
        return False

def now_cycles() -> int:
    return int(get_sim_time("ns")) // CLK_NS

class FeedProbe:
    """Cycles in which a real activation row enters the array (RTL hierarchy only)."""

    def __init__(self, dut):
        self.cycles: list[int] = []
        if _has_rtl_hierarchy():
            cocotb.start_soon(self._run(dut))

    async def _run(self, dut):
        valid = dut.a_sel_oh
        while True:
            await RisingEdge(dut.i_clk)
            await ReadOnly()
            if int(valid.value):
                self.cycles.append(now_cycles())

    def utilisation(self) -> float | None:
        """Rows fed / cycles from the first to the last fed row."""
        if not self.cycles:
            return None
        return len(self.cycles) / (self.cycles[-1] - self.cycles[0] + 1)

    def gaps(self) -> list[tuple[int, int]]:
        """(rows fed before the gap, idle cycles) for every stretch without a row."""
        return [(i + 1, b - a - 1) for i, (a, b) in enumerate(zip(self.cycles, self.cycles[1:])) if b - a > 1]


class Accel:
    def __init__(self, dut, apb: ApbMaster, host: HostPort):
        self.dut, self.apb, self.host = dut, apb, host
        self.rq = Rq()

    async def write_matrix(self, buf: int, matrix, row0: int = 0):
        await self.host.write((buf_addr(buf, row0 + r), pack_row(v)) for r, v in enumerate(matrix))

    async def write_weights(self, buf: int, slot: int, w):
        await self.write_matrix(buf, w, slot * N)

    async def load_slots(self, rng, buf: int = 0):
        """random weights into every slot of buf, returned."""
        slots = [random_matrix(rng, N) for _ in range(W_SLOTS)]
        for s, w in enumerate(slots):
            await self.write_weights(buf, s, w)
        return slots

    async def read_matrix(self, buf: int, rows: int) -> list[list[int]]:
        return [unpack_row(x) for x in await self.host.read(buf_addr(buf, r) for r in range(rows))]

    async def push(self, job: Job, rq: Rq | None = None):
        if rq is not None and rq != self.rq:
            assert await self.apb.write(CSR_RQ, rq.word()) == 0
            self.rq = rq
        assert await self.apb.write(CSR_JOB, job.word()) == 0

    async def status(self) -> int:
        value, err = await self.apb.read(CSR_STATUS)
        assert err == 0
        return value

    async def wait_idle(self, timeout: int = 5000):
        for _ in range(timeout):
            if not (await self.status()) & STATUS_BUSY:
                return
        raise TimeoutError("accelerator still busy")


async def setup(dut) -> Accel:
    cocotb.start_soon(Clock(dut.i_clk, CLK_NS, unit="ns").start())
    cocotb.start_soon(Clock(dut.i_clk_io, CLK_NS * IO_DIV, unit="ns").start())
    apb, host = ApbMaster(dut, dut.i_clk_io), HostPort(dut, dut.i_clk)
    dut.i_rstn.value = 0
    await Timer(35, unit="ns")
    dut.i_rstn.value = 1
    await ClockCycles(dut.i_clk_io, 4)
    return Accel(dut, apb, host)


# CSRs and host port
@cocotb.test()
async def csr_map(dut):
    acc = await setup(dut)
    apb = acc.apb
    for addr, reset in ((CSR_CTRL, 0), (CSR_STATUS, 0), (CSR_JOB, 0), (CSR_RQ, RQ_RESET), (CSR_EVENTS, 0)):
        assert await apb.read(addr) == (reset, 0), f"reset value at {addr:#x}"
    assert await apb.write(CSR_RQ, 0xDEAD_BEEF) == 0
    assert await apb.read(CSR_RQ) == (0xDE0D_BEEF, 0), "mult[15:0] shift[20:16] zp[31:24]"
    assert await apb.write(CSR_CTRL, 0xFFFF_FFFF) == 0
    assert await apb.read(CSR_CTRL) == (CTRL_IRQ_EN, 0)
    assert await apb.write(CSR_EVENTS, 0x7) == 0
    assert await apb.read(CSR_EVENTS) == (0, 0), "write-1-to-clear flags cannot be set by software"
    assert dut.o_irq.value == 0
    assert (await apb.read(0x40))[1] == 1, "unmapped address must PSLVERR"
    assert await apb.write(CSR_STATUS, 0) == 1, "read-only register must PSLVERR on write"
    assert await acc.status() == 0, "no job may start without a JOB write"


@cocotb.test()
async def host_port_map_and_errors(dut):
    acc = await setup(dut)
    rng = random.Random(1)
    data = {(b, r): rng.getrandbits(8 * N) for b in range(NBUFS) for r in (0, 1, BUF_ROWS - 1)}
    await acc.host.write((buf_addr(b, r), v) for (b, r), v in data.items())
    got = await acc.host.read(buf_addr(b, r) for b, r in data)
    assert got == list(data.values())

    bad = [1 << HOST_ADDR_W, buf_addr(1, 0) | 4, 0x8000_0000 | buf_addr(1, 0)]   # beyond the map, offset, high bit
    assert await acc.apb.read(CSR_EVENTS) == (0, 0)
    await acc.host.write((a, (1 << (8 * N)) - 1) for a in bad)
    assert await acc.host.read(bad) == [0] * len(bad)
    assert await acc.apb.read(CSR_EVENTS) == (EV_ADDR_ERR, 0)
    assert await acc.host.read([buf_addr(0, 0), buf_addr(1, 0)]) == [data[(0, 0)], data[(1, 0)]], "no aliasing"
    assert await acc.apb.write(CSR_EVENTS, EV_ADDR_ERR) == 0
    assert await acc.apb.read(CSR_EVENTS) == (0, 0)


@cocotb.test()
async def host_port_throughput(dut):
    acc = await setup(dut)
    rng = random.Random(2)
    rows = [rng.getrandbits(8 * N) for _ in range(BUF_ROWS)]

    t0 = now_cycles()
    await acc.host.write((buf_addr(1, r), v) for r, v in enumerate(rows))
    t_wr = now_cycles() - t0
    t0 = now_cycles()
    assert await acc.host.read(buf_addr(1, r) for r in range(BUF_ROWS)) == rows
    t_rd = now_cycles() - t0

    rows2 = [rng.getrandbits(8 * N) for _ in range(BUF_ROWS)]
    t0 = now_cycles()
    wr = cocotb.start_soon(acc.host.write((buf_addr(2, r), v) for r, v in enumerate(rows2)))
    got = await acc.host.read(buf_addr(1, r) for r in range(BUF_ROWS))
    await wr
    t_both = now_cycles() - t0
    assert got == rows
    assert await acc.host.read(buf_addr(2, r) for r in range(BUF_ROWS)) == rows2
    dut._log.info(f"{BUF_ROWS} rows: write {t_wr} cycles, read {t_rd} cycles, write+read concurrently {t_both} cycles")
    assert t_wr <= 2*BUF_ROWS + 3 and t_rd <= 2*BUF_ROWS + 7 and t_both <= 2*BUF_ROWS + 7, "stream bubbles"


@cocotb.test()
async def stalled_write_head(dut):
    """Hold an assembled row behind issue and stall the next packet."""
    if not _has_rtl_hierarchy():
        return
    acc = await setup(dut)
    rng = random.Random(91)
    w, a = random_matrix(rng, N), random_matrix(rng, BUF_ROWS)
    await acc.write_weights(0, 0, w)
    await acc.write_matrix(1, a)
    rq = Rq(65535, 31, -128)
    await acc.push(Job(BUF_ROWS, a_buf=1, r_buf=2), rq)
    for _ in range(128):
        await RisingEdge(dut.i_clk)
        if int(dut.is_sel.value) == 2:
            break
    else:
        raise AssertionError("activation issue never started")
    beats = [(buf_addr(b, 0), rng.getrandbits(8 * N)) for b in (1, 3, 4)]
    writer = cocotb.start_soon(acc.host.write(beats))
    await ClockCycles(dut.i_clk, 6)
    assert int(dut.s_axis_tready.value) == 0
    assert int(dut.hw_pend.value) == (1 << 1)
    await writer
    assert await acc.host.read(addr for addr, _ in beats) == [word for _, word in beats]
    assert await acc.read_matrix(2, BUF_ROWS) == gemm_rq(a, w, rq)


@cocotb.test()
async def gemm_jobs(dut):
    acc = await setup(dut)
    rng = random.Random(3)
    slots = await acc.load_slots(rng)
    small = [[rng.randint(-3, 3) for _ in range(N)] for _ in range(N)]
    await acc.write_weights(7, 0, small)

    cases = [  # (rows, w_buf, w_slot, reuse_w, rq, activations)
        (1, 0, 0, False, Rq(), None),                                        # identity: saturates
        (8, 7, 0, False, Rq(), [[rng.randint(-3, 3) for _ in range(N)] for _ in range(8)]),  # identity, in range
        (5, 0, 1, False, random_rq(rng), None),
        (N, 0, 2, False, Rq(mult=1, shift=1), None),                         # round half up
        (BUF_ROWS, 0, 3, False, random_rq(rng), None),
        (7, 0, 3, True, Rq(mult=0xFFFF, shift=31, zp=-128), None),           # reuse slot 3's weights
        (3, 0, 3, True, Rq(mult=0xFFFF, shift=12, zp=127), None),
        (2, 0, 1, False, Rq(mult=0, shift=0, zp=-7), None),
    ]
    weights = None
    for i, (rows, w_buf, w_slot, reuse, rq, acts) in enumerate(cases):
        acts = acts or random_matrix(rng, rows)
        if not reuse:
            weights = small if w_buf == 7 else slots[w_slot]
        a_buf, r_buf = 1 + i % 3, 4 + i % 3
        await acc.write_matrix(a_buf, acts)
        await acc.push(Job(rows, a_buf, r_buf, w_buf, w_slot, reuse), rq)
        got = await acc.read_matrix(r_buf, rows)        # waits for the job's results
        exp = gemm_rq(acts, weights, rq)
        for r in range(rows):
            assert got[r] == exp[r], f"case {i} row {r}\n exp {exp[r]}\n got {got[r]}"
    status = await acc.status()
    assert status_jobs_done(status) == len(cases) and not status & STATUS_BUSY


async def run_stream(acc: Accel, jobs, acts, rq: Rq, weights_of, preloaded=None):
    pushed = [Event() for _ in jobs]
    read_done = [Event() for _ in jobs]
    results = [None] * len(jobs)

    def last_user(j, role):
        return next((k for k in range(j - 1, -1, -1) if getattr(jobs[k], role) == getattr(jobs[j], role)), None)

    async def after(*ks):
        for k in ks:
            if k is not None and k >= 0:
                await read_done[k].wait()

    async def push_in_order(j, job, prev):
        if prev is not None:
            await prev
        await after(last_user(j, "r_buf"), j - QUEUE)   # the output buffer and a queue slot are free
        await acc.push(job, rq)
        pushed[j].set()

    async def writer():
        push = None
        for j, job in enumerate(jobs):
            if acts[j] is not None:
                await after(last_user(j, "a_buf"))
                await acc.write_matrix(job.a_buf, acts[j])
            push = cocotb.start_soon(push_in_order(j, job, push))
        await push

    async def request_results():
        for j, job in enumerate(jobs):
            await pushed[j].wait()
            header = buf_addr(job.r_buf, 0) | ((job.rows-1) << 32)
            await acc.host.tx.send([(header, 1)])

    async def reader():
        for j, job in enumerate(jobs):
            results[j] = [unpack_row(row) for row in await acc.host.receive([job.rows])]
            read_done[j].set()

    w = cocotb.start_soon(writer())
    requests = cocotb.start_soon(request_results())
    await reader()
    await requests
    await w
    a_of = dict(preloaded or {})
    for j, job in enumerate(jobs):
        if acts[j] is not None:
            a_of[job.a_buf] = acts[j]
        assert results[j] == gemm_rq(a_of[job.a_buf], weights_of(j), rq), f"job {j} ({job})"


def log_util(dut, what: str, probe: FeedProbe):
    util = probe.utilisation()
    if util is None:
        dut._log.info(f"{what}: utilisation not measured (no RTL hierarchy)")
        return
    dut._log.info(f"{what}: array utilisation {util:.3f} (rows fed / cycles, first to last row); "
                  f"idle stretches (after row, cycles): {probe.gaps()}")
    assert util > 0.44, f"below half-rate stream budget: {util:.3f}"


@cocotb.test()
async def stream_triple_buffered(dut):
    acc = await setup(dut)
    probe = FeedProbe(dut)
    rng = random.Random(4)
    m, n_jobs = BUF_ROWS, 12
    slots = await acc.load_slots(rng)
    jobs, slot_of = [], []
    for j in range(n_jobs):
        reuse = j % 3 == 2
        slot_of.append(slot_of[-1] if reuse else j % W_SLOTS)
        jobs.append(Job(m, a_buf=1 + j % 4, r_buf=5 + j % 3, w_buf=0, w_slot=slot_of[-1], reuse_w=reuse))
    acts = [random_matrix(rng, m) for _ in jobs]
    await run_stream(acc, jobs, acts, random_rq(rng), lambda j: slots[slot_of[j]])
    log_util(dut, f"{n_jobs} jobs x {m} rows, fresh A each, new W on 2 of 3", probe)


@cocotb.test()
async def n_tiling_utilisation(dut):
    """C[64 x 128] = A[64 x 16] * W[16 x 128]: one A buffer, new weights every job, results rotating."""
    acc = await setup(dut)
    probe = FeedProbe(dut)
    rng = random.Random(5)
    m = BUF_ROWS
    slots = await acc.load_slots(rng)
    a = random_matrix(rng, m)
    await acc.write_matrix(1, a)
    jobs = [Job(m, a_buf=1, r_buf=2 + j % 6, w_buf=0, w_slot=j % W_SLOTS) for j in range(2 * W_SLOTS)]
    await run_stream(acc, jobs, [None] * len(jobs), Rq(mult=1, shift=8),
                     lambda j: slots[j % W_SLOTS], preloaded={1: a})
    log_util(dut, f"{len(jobs)} jobs x {m} rows, shared A, new W every job", probe)


@cocotb.test()
async def chained_layers(dut):
    acc = await setup(dut)
    rng = random.Random(6)
    x, w1, w2 = random_matrix(rng, BUF_ROWS), random_matrix(rng, N), random_matrix(rng, N)
    rq1, rq2 = random_rq(rng), random_rq(rng)
    await acc.write_weights(0, 0, w1)
    await acc.write_weights(0, 1, w2)
    await acc.write_matrix(1, x)
    await acc.push(Job(BUF_ROWS, a_buf=1, r_buf=2, w_buf=0, w_slot=0), rq1)
    await acc.push(Job(BUF_ROWS, a_buf=2, r_buf=3, w_buf=0, w_slot=1), rq2)
    y1 = gemm_rq(x, w1, rq1)
    assert await acc.read_matrix(3, BUF_ROWS) == gemm_rq(y1, w2, rq2)
    assert await acc.read_matrix(2, BUF_ROWS) == y1


@cocotb.test()
async def queue_overflow_and_irq(dut):
    acc = await setup(dut)
    rng = random.Random(7)
    w, a = random_matrix(rng, N), random_matrix(rng, BUF_ROWS)
    await acc.write_weights(0, 0, w)
    await acc.write_matrix(1, a)
    assert await acc.apb.write(CSR_CTRL, CTRL_IRQ_EN) == 0
    rq = random_rq(rng)
    for j in range(QUEUE):
        await acc.push(Job(BUF_ROWS, a_buf=1, r_buf=2 + j, w_buf=0, w_slot=0, reuse_w=j > 0), rq)
    status = await acc.status()
    assert status & STATUS_FULL and status_queued(status) == QUEUE, f"STATUS={status:#x}"
    assert dut.o_irq.value == 0
    await acc.push(Job(1, a_buf=1, r_buf=6, w_buf=0, w_slot=0))
    assert await acc.apb.read(CSR_EVENTS) == (EV_OVERFLOW, 0)
    assert dut.o_irq.value == 1
    exp = gemm_rq(a, w, rq)
    for j in range(QUEUE):
        assert await acc.read_matrix(2 + j, BUF_ROWS) == exp, f"job {j}"
    await acc.wait_idle()
    status = await acc.status()
    assert status_jobs_done(status) == QUEUE and status_queued(status) == 0
    assert await acc.apb.read(CSR_EVENTS) == (EV_OVERFLOW | EV_DONE, 0)
    assert await acc.apb.write(CSR_EVENTS, EV_OVERFLOW | EV_DONE) == 0
    await RisingEdge(dut.i_clk_io)
    assert dut.o_irq.value == 0


@cocotb.test()
async def ordering(dut):
    acc = await setup(dut)
    rng = random.Random(8)
    w0, w1, a = random_matrix(rng, N), random_matrix(rng, N), random_matrix(rng, BUF_ROWS)
    await acc.write_weights(0, 0, w0)
    await acc.write_matrix(1, a)
    await acc.host.write((buf_addr(2, r), 0x5A5A) for r in range(BUF_ROWS))   # stale marker
    rq = random_rq(rng)
    await acc.push(Job(BUF_ROWS, a_buf=1, r_buf=2, w_buf=0, w_slot=0), rq)
    await acc.write_weights(0, 1, w1)
    await acc.push(Job(BUF_ROWS, a_buf=1, r_buf=3, w_buf=0, w_slot=1), rq)
    assert await acc.read_matrix(2, BUF_ROWS) == gemm_rq(a, w0, rq)
    assert await acc.read_matrix(3, BUF_ROWS) == gemm_rq(a, w1, rq)


@cocotb.test()
async def reset_mid_job(dut):
    acc = await setup(dut)
    await acc.push(Job(BUF_ROWS, a_buf=1, r_buf=2))
    await ClockCycles(dut.i_clk, 30)
    await FallingEdge(dut.i_clk)
    dut.i_rstn.value = 0 # async assert
    await Timer(1, unit="ns")
    dut.i_rstn.value = 1
    await ClockCycles(dut.i_clk_io, 4)
    assert await acc.status() == 0
    assert dut.s_axis_tready.value == 1 and dut.m_axis_tvalid.value == 0
    acc.rq = None                                     # CSRs are back at reset values
    await acc.push(Job(1, a_buf=1, r_buf=2), Rq())    # and the queue works again
    await acc.read_matrix(2, 1)
    assert status_jobs_done(await acc.status()) == 1


@cocotb.test()
async def axis_stalls_and_framing(dut):
    acc = await setup(dut)
    rng = random.Random(790)
    rows = [rng.getrandbits(128) for _ in range(64)]
    addrs = [buf_addr(0, i) for i in range(64)]
    await acc.host.write(zip(addrs, rows))
    await FallingEdge(dut.i_clk)
    dut.m_axis_tready.value = 0
    reader = cocotb.start_soon(acc.host.read(addrs))
    await ClockCycles(dut.i_clk, 12)
    assert dut.m_axis_tvalid.value
    for _ in range(350):
        await FallingEdge(dut.i_clk)
        dut.m_axis_tready.value = rng.getrandbits(1)
    await FallingEdge(dut.i_clk)
    dut.m_axis_tready.value = 1
    assert await reader == rows
    await acc.host.tx.send([(addrs[0], 0), (123, 1)])
    assert await acc.host.read(addrs[:1]) == rows[:1]
    assert await acc.apb.read(CSR_EVENTS) == (EV_ADDR_ERR, 0)


@cocotb.test()
async def axis_reset_and_boundary(dut):
    acc = await setup(dut)
    end = buf_addr(NBUFS-1, BUF_ROWS-1)
    await acc.host.write([(0, 17)])
    await acc.host.tx.send([(end, 0), (1, 0), (2, 0), (3, 0), (4, 1)])
    assert await acc.host.read([end, 0]) == [1 + (2 << 64), 17]
    assert await acc.apb.read(CSR_EVENTS) == (EV_ADDR_ERR, 0)
    await acc.host.tx.send([(0, 0), (42, 0)])
    await FallingEdge(dut.i_clk)
    dut.i_rstn.value = 0
    await ClockCycles(dut.i_clk_io, 3)
    dut.i_rstn.value = 1
    await ClockCycles(dut.i_clk_io, 4)
    assert await acc.host.read([0]) == [17]


@cocotb.test()
async def every_buffer_every_role(dut):
    """Every physical pair serves W, A and R; distinct signed lanes check both halves."""
    acc = await setup(dut)
    weights = [[int(r == c) for c in range(N)] for r in range(N)]
    for w_buf in range(NBUFS):
        a_buf, r_buf = (w_buf + 1) % NBUFS, (w_buf + 2) % NBUFS
        acts = [[((w_buf * 17 + row * 11 + lane * 7) % 101) - 50
                 for lane in range(N)] for row in range(5)]
        await acc.write_weights(w_buf, w_buf % W_SLOTS, weights)
        await acc.write_matrix(a_buf, acts)
        await acc.push(Job(len(acts), a_buf, r_buf, w_buf, w_buf % W_SLOTS), Rq())
        got = await acc.read_matrix(r_buf, len(acts))
        assert got == acts, f"identity GEMM failed: W=B{w_buf}, A=B{a_buf}, R=B{r_buf}"
        await acc.wait_idle()
        dut._log.info("BUFFER ROLE PASS: W=B%d A=B%d R=B%d; all 16 lanes", w_buf, a_buf, r_buf)
