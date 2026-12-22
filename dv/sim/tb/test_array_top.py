# array_top integration: CSRs, host buffer ports, buffer roles, job queue, requant, util
import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, Event, FallingEdge, ReadOnly, RisingEdge, Timer
from cocotb.utils import get_sim_time

from helpers.array_model import (
    A_BUFS, BUF_ROWS, CSR_CTRL, CSR_EVENTS, CSR_JOB, CSR_RQ, CSR_STATUS, CTRL_IRQ_EN, EV_ADDR_ERR, EV_DONE,
    EV_OVERFLOW, HOST_ADDR_W, N, NBUFS, QUEUE, R_BUFS, RQ_RESET, STATUS_BUSY, STATUS_FULL, W_BUFS, W_SLOTS,
    Job, Rq, buf_addr, gemm_rq, pack_row, port_of, random_matrix, random_rq, status_jobs_done, status_queued,
    unpack_row,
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


class BankProbe:
    """Cycles in which each A bank is read by issue or written by write-back (RTL hierarchy only)."""

    def __init__(self, dut):
        self.reads: dict[int, list[int]] = {b: [] for b in A_BUFS}
        self.writes: dict[int, list[int]] = {b: [] for b in A_BUFS}
        self.active = _has_rtl_hierarchy()
        if self.active:
            cocotb.start_soon(self._run(dut))

    async def _run(self, dut):
        while True:
            await RisingEdge(dut.i_clk)
            await ReadOnly()
            is_sel, r_sel = int(dut.is_sel.value), int(dut.r_sel.value)   # r_sel bit b is A bank b
            for b in A_BUFS:
                if is_sel >> b & 1:
                    self.reads[b].append(now_cycles())
                if r_sel >> b & 1:
                    self.writes[b].append(now_cycles())


class Accel:
    def __init__(self, dut, apb: ApbMaster, host: HostPort):
        self.dut, self.apb, self.host = dut, apb, host
        self.rq = Rq()

    async def write_matrix(self, buf: int, matrix, row0: int = 0, port: str | None = None):
        """On port, or on the port that owns buf."""
        await self.host.write(((buf_addr(buf, row0 + r), pack_row(v)) for r, v in enumerate(matrix)), port)

    async def write_weights(self, buf: int, slot: int, w, port: str | None = None):
        await self.write_matrix(buf, w, slot * N, port)

    async def load_slots(self, rng, buf: int = W_BUFS[0]):
        """random weights into every slot of buf, returned."""
        slots = [random_matrix(rng, N) for _ in range(W_SLOTS)]
        for s, w in enumerate(slots):
            await self.write_weights(buf, s, w)
        return slots

    async def read_matrix(self, buf: int, rows: int) -> list[list[int]]:
        return [unpack_row(x) for x in await self.host.read(buf_addr(buf, r) for r in range(rows))]

    async def push(self, job: Job, rq: Rq | None = None):
        assert job.valid(), job
        if rq is not None and rq != self.rq:
            assert await self.apb.write(CSR_RQ, rq.word()) == 0
            self.rq = rq
        assert await self.apb.write(CSR_JOB, job.word()) == 0

    async def status(self) -> int:
        value, err = await self.apb.read(CSR_STATUS)
        assert err == 0
        return value

    async def events(self) -> int:
        await ClockCycles(self.dut.i_clk_io, 2)      # let the last request's event reach the CSR
        value, err = await self.apb.read(CSR_EVENTS)
        assert err == 0
        return value

    async def take_addr_err(self, what: str):
        """Expect EVENTS.addr_err, then clear it."""
        assert await self.events() & EV_ADDR_ERR, f"no addr_err: {what}"
        assert await self.apb.write(CSR_EVENTS, EV_ADDR_ERR) == 0

    async def wait_idle(self, timeout: int = 5000):
        for _ in range(timeout):
            if not (await self.status()) & STATUS_BUSY:
                return
        raise TimeoutError("accelerator still busy")


async def setup(dut) -> Accel:
    cocotb.start_soon(Clock(dut.i_clk, CLK_NS, unit="ns").start())
    cocotb.start_soon(Clock(dut.i_clk_io, CLK_NS * IO_DIV, unit="ns").start())
    apb, host = ApbMaster(dut, dut.i_clk_io), HostPort(dut, dut.i_clk, port_of)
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
    data = {(b, r): rng.getrandbits(8 * N) for b in A_BUFS for r in (0, 1, BUF_ROWS - 1)}
    await acc.host.write((buf_addr(b, r), v) for (b, r), v in data.items())
    got = await acc.host.read(buf_addr(b, r) for b, r in data)
    assert got == list(data.values())

    bad = [1 << HOST_ADDR_W, buf_addr(1, 0) | 4, 0x8000_0000 | buf_addr(1, 0)]   # beyond the map, offset, high bit
    assert await acc.apb.read(CSR_EVENTS) == (0, 0)
    await acc.host.write(((a, (1 << (8 * N)) - 1) for a in bad), "a")
    assert await acc.host.read(bad) == [0] * len(bad)
    assert await acc.apb.read(CSR_EVENTS) == (EV_ADDR_ERR, 0)
    assert await acc.apb.write(CSR_EVENTS, EV_ADDR_ERR) == 0
    await acc.host.write(((a, (1 << (8 * N)) - 1) for a in bad), "w")
    await acc.take_addr_err("bad header on s_axis_w")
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
    await acc.write_weights(W_BUFS[0], 0, w)
    await acc.write_matrix(1, a)
    rq = Rq(65535, 31, -128)
    await acc.push(Job(BUF_ROWS, a_buf=1, r_buf=2), rq)
    for _ in range(128):
        await RisingEdge(dut.i_clk)
        if int(dut.is_sel.value) == 2:
            break
    else:
        raise AssertionError("activation issue never started")
    beats = [(buf_addr(b, 0), rng.getrandbits(8 * N)) for b in (1, 3, 0)]
    writer = cocotb.start_soon(acc.host.write(beats))
    await ClockCycles(dut.i_clk, 6)
    assert int(dut.s_axis_a_tready.value) == 0
    assert int(dut.hw_pend_a.value) == (1 << 1)
    await writer
    assert await acc.host.read(addr for addr, _ in beats) == [word for _, word in beats]
    assert await acc.read_matrix(2, BUF_ROWS) == gemm_rq(a, w, rq)


@cocotb.test()
async def gemm_jobs(dut):
    acc = await setup(dut)
    rng = random.Random(3)
    slots = await acc.load_slots(rng)
    small = [[rng.randint(-3, 3) for _ in range(N)] for _ in range(N)]
    await acc.write_weights(W_BUFS[1], 0, small)

    cases = [  # (rows, w_buf, w_slot, reuse_w, rq, activations)
        (1, W_BUFS[0], 0, False, Rq(), None),                                # identity: saturates
        (8, W_BUFS[1], 0, False, Rq(), [[rng.randint(-3, 3) for _ in range(N)] for _ in range(8)]),  # in range
        (5, W_BUFS[0], 1, False, random_rq(rng), None),
        (N, W_BUFS[0], 2, False, Rq(mult=1, shift=1), None),                 # round half up
        (BUF_ROWS, W_BUFS[0], 3, False, random_rq(rng), None),
        (7, W_BUFS[0], 3, True, Rq(mult=0xFFFF, shift=31, zp=-128), None),   # reuse slot 3's weights
        (3, W_BUFS[0], 3, True, Rq(mult=0xFFFF, shift=12, zp=127), None),
        (2, W_BUFS[0], 1, False, Rq(mult=0, shift=0, zp=-7), None),
    ]
    weights = None
    for i, (rows, w_buf, w_slot, reuse, rq, acts) in enumerate(cases):
        acts = acts or random_matrix(rng, rows)
        if not reuse:
            weights = small if w_buf == W_BUFS[1] else slots[w_slot]
        a_buf, r_buf = A_BUFS[i % 4], (R_BUFS[0], R_BUFS[1], A_BUFS[(i + 1) % 4])[i % 3]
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
            await acc.host.a.send([(header, 1)])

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
    """A rotating over the four A banks, results over the two R banks, weights from both W banks."""
    acc = await setup(dut)
    probe = FeedProbe(dut)
    rng = random.Random(4)
    m, n_jobs = BUF_ROWS, 12
    slots = {}
    for b in W_BUFS:
        slots[b] = await acc.load_slots(rng, b)
    jobs, src_of = [], []
    for j in range(n_jobs):
        reuse = j % 3 == 2
        src_of.append(src_of[-1] if reuse else (W_BUFS[j % 2], j % W_SLOTS))
        jobs.append(Job(m, a_buf=A_BUFS[j % 4], r_buf=R_BUFS[j % 2],
                        w_buf=src_of[-1][0], w_slot=src_of[-1][1], reuse_w=reuse))
    acts = [random_matrix(rng, m) for _ in jobs]
    await run_stream(acc, jobs, acts, random_rq(rng), lambda j: slots[src_of[j][0]][src_of[j][1]])
    log_util(dut, f"{n_jobs} jobs x {m} rows, fresh A each, new W on 2 of 3", probe)


@cocotb.test()
async def n_tiling_utilisation(dut):
    """C[64 x 128] = A[64 x 16] * W[16 x 128]: one A buffer, new weights every job, results rotating."""
    acc = await setup(dut)
    probe = FeedProbe(dut)
    rng = random.Random(5)
    m = BUF_ROWS
    slots = {}
    for b in W_BUFS:
        slots[b] = await acc.load_slots(rng, b)
    a = random_matrix(rng, m)
    await acc.write_matrix(A_BUFS[0], a)
    outs = (*A_BUFS[1:], *R_BUFS)
    src = [(W_BUFS[(j // W_SLOTS) % 2], j % W_SLOTS) for j in range(2 * W_SLOTS)]
    jobs = [Job(m, a_buf=A_BUFS[0], r_buf=outs[j % len(outs)], w_buf=b, w_slot=s) for j, (b, s) in enumerate(src)]
    await run_stream(acc, jobs, [None] * len(jobs), Rq(mult=1, shift=8),
                     lambda j: slots[src[j][0]][src[j][1]], preloaded={A_BUFS[0]: a})
    log_util(dut, f"{len(jobs)} jobs x {m} rows, shared A, new W every job", probe)


@cocotb.test()
async def chained_layers(dut):
    """Loop-back: each layer writes the A bank the next one reads, A0 -> A1 -> A2 -> A3 -> R6, all
    queued at once. A layer's issue must wait for the previous layer's last write-back."""
    acc = await setup(dut)
    rng = random.Random(6)
    chain = [*A_BUFS, R_BUFS[0]]
    layers = len(chain) - 1
    assert layers <= QUEUE
    x = random_matrix(rng, BUF_ROWS)
    ws = [random_matrix(rng, N) for _ in range(layers)]
    rqs = [random_rq(rng) for _ in range(layers)]
    for i, w in enumerate(ws):
        await acc.write_weights(W_BUFS[i % 2], i // 2, w)
    await acc.write_matrix(chain[0], x)
    probe = BankProbe(dut)
    for i in range(layers):
        await acc.push(Job(BUF_ROWS, a_buf=chain[i], r_buf=chain[i + 1], w_buf=W_BUFS[i % 2], w_slot=i // 2), rqs[i])
    ys = [x]
    for i in range(layers):
        ys.append(gemm_rq(ys[-1], ws[i], rqs[i]))
    assert await acc.read_matrix(chain[-1], BUF_ROWS) == ys[-1]
    for i in range(1, layers):
        assert await acc.read_matrix(chain[i], BUF_ROWS) == ys[i], f"layer {i} output in A{chain[i]}"
    if probe.active:
        for b in chain[1:-1]:
            writes, reads = probe.writes[b], probe.reads[b]
            assert len(writes) == len(reads) == BUF_ROWS, (b, len(writes), len(reads))
            dut._log.info(f"A{b}: written cycles {writes[0]}-{writes[-1]}, read cycles {reads[0]}-{reads[-1]}")
            assert reads[0] > writes[-1], f"A{b} read before its last loop-back write"


@cocotb.test()
async def queue_overflow_and_irq(dut):
    acc = await setup(dut)
    rng = random.Random(7)
    w, a = random_matrix(rng, N), random_matrix(rng, BUF_ROWS)
    await acc.write_weights(W_BUFS[0], 0, w)
    await acc.write_matrix(1, a)
    assert await acc.apb.write(CSR_CTRL, CTRL_IRQ_EN) == 0
    rq = random_rq(rng)
    outs = (A_BUFS[2], A_BUFS[3], R_BUFS[0], R_BUFS[1])
    for j in range(QUEUE):
        await acc.push(Job(BUF_ROWS, a_buf=1, r_buf=outs[j], w_slot=0, reuse_w=j > 0), rq)
    status = await acc.status()
    assert status & STATUS_FULL and status_queued(status) == QUEUE, f"STATUS={status:#x}"
    assert dut.o_irq.value == 0
    await acc.push(Job(1, a_buf=1, r_buf=R_BUFS[0], w_slot=0))
    assert await acc.apb.read(CSR_EVENTS) == (EV_OVERFLOW, 0)
    assert dut.o_irq.value == 1
    exp = gemm_rq(a, w, rq)
    for j in range(QUEUE):
        assert await acc.read_matrix(outs[j], BUF_ROWS) == exp, f"job {j}"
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
    await acc.write_weights(W_BUFS[0], 0, w0)
    await acc.write_matrix(1, a)
    await acc.host.write((buf_addr(2, r), 0x5A5A) for r in range(BUF_ROWS))   # stale marker
    rq = random_rq(rng)
    await acc.push(Job(BUF_ROWS, a_buf=1, r_buf=2, w_buf=W_BUFS[0], w_slot=0), rq)
    await acc.write_weights(W_BUFS[0], 1, w1)
    await acc.push(Job(BUF_ROWS, a_buf=1, r_buf=3, w_buf=W_BUFS[0], w_slot=1), rq)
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
    assert dut.s_axis_a_tready.value == 1 and dut.s_axis_w_tready.value == 1 and dut.m_axis_tvalid.value == 0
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
    await acc.host.a.send([(addrs[0], 0), (123, 1)])
    assert await acc.host.read(addrs[:1]) == rows[:1]
    assert await acc.apb.read(CSR_EVENTS) == (EV_ADDR_ERR, 0)


@cocotb.test()
async def axis_reset_and_boundary(dut):
    acc = await setup(dut)
    a_end, w_end = buf_addr(A_BUFS[-1], BUF_ROWS-1), buf_addr(W_BUFS[-1], BUF_ROWS-1)
    end = buf_addr(NBUFS-1, BUF_ROWS-1)
    await acc.host.write([(0, 17)])
    # a burst from the last A row runs into a W bank: the first row lands, the second is dropped
    await acc.host.a.send([(a_end, 0), (1, 0), (2, 0), (3, 0), (4, 1)])
    assert await acc.host.read([a_end]) == [1 + (2 << 64)]
    await acc.take_addr_err("s_axis_a burst into a W bank")
    # the same at the end of the W banks, into an R bank
    await acc.host.w.send([(w_end, 0), (1, 0), (2, 0), (3, 0), (4, 1)])
    await acc.take_addr_err("s_axis_w burst into an R bank")
    # the map ends in an R bank: its row is dropped, then the burst runs off the end
    await acc.host.a.send([(end, 0), (1, 0), (2, 0), (3, 0), (4, 1)])
    await acc.take_addr_err("s_axis_a burst off the end of the map")
    # a read burst off the end returns zeros past it
    last = await acc.host.read([end])
    await acc.host.a.send([(end | (1 << 32), 1)])
    assert await acc.host.receive([2]) == [last[0], 0]
    await acc.take_addr_err("read burst off the end of the map")
    await acc.host.a.send([(0, 0), (42, 0)])
    await acc.host.w.send([(w_end, 0), (42, 0)])
    await FallingEdge(dut.i_clk)
    dut.i_rstn.value = 0
    await ClockCycles(dut.i_clk_io, 3)
    dut.i_rstn.value = 1
    await ClockCycles(dut.i_clk_io, 4)
    assert await acc.host.read([0]) == [17]
    assert not await acc.events() & EV_ADDR_ERR


@cocotb.test()
async def every_buffer_every_role(dut):
    """Every bank in each role it can hold: each A bank as input and as loop-back output, both R
    banks, every weight slot of both W banks. Distinct signed lanes check both halves."""
    acc = await setup(dut)
    weights = [[int(r == c) for c in range(N)] for r in range(N)]
    loops = [A_BUFS[(i + 1) % len(A_BUFS)] for i in range(len(A_BUFS))]
    outs = loops + [R_BUFS[i % len(R_BUFS)] for i in range(len(A_BUFS))]
    for i, r_buf in enumerate(outs):
        a_buf = A_BUFS[i % len(A_BUFS)]
        w_buf, w_slot = W_BUFS[i % len(W_BUFS)], (i // len(W_BUFS)) % W_SLOTS
        acts = [[((i * 17 + row * 11 + lane * 7) % 101) - 50 for lane in range(N)] for row in range(5)]
        await acc.write_weights(w_buf, w_slot, weights)
        await acc.write_matrix(a_buf, acts)
        await acc.push(Job(len(acts), a_buf, r_buf, w_buf, w_slot), Rq())
        got = await acc.read_matrix(r_buf, len(acts))
        assert got == acts, f"identity GEMM failed: W=B{w_buf}.{w_slot}, A=B{a_buf}, R=B{r_buf}"
        await acc.wait_idle()
        dut._log.info("BUFFER ROLE PASS: W=B%d slot %d A=B%d R=B%d; all 16 lanes", w_buf, w_slot, a_buf, r_buf)
    assert not await acc.events() & EV_ADDR_ERR


@cocotb.test()
async def successive_requant_configs(dut):
    """Change all metadata at adjacent row boundaries, including one-row jobs."""
    acc = await setup(dut)
    rng = random.Random(174)
    weights = [[int(i == j) for j in range(N)] for i in range(N)]
    activations = random_matrix(rng, BUF_ROWS)
    await acc.write_weights(W_BUFS[0], 0, weights)
    await acc.write_matrix(1, activations)
    probe = FeedProbe(dut)
    cases = [(BUF_ROWS, Rq(mult=1, shift=0, zp=1)),
             (1, Rq(mult=3, shift=2, zp=-17)),
             (1, Rq(mult=65535, shift=31, zp=44)),
             (4, Rq(mult=129, shift=8, zp=9))]
    outs = (A_BUFS[2], A_BUFS[3], R_BUFS[0], R_BUFS[1])
    for i, (rows, rq) in enumerate(cases):
        await acc.push(Job(rows, a_buf=1, r_buf=outs[i], reuse_w=i > 0), rq)
    await acc.wait_idle()
    for i, (rows, rq) in enumerate(cases):
        assert await acc.read_matrix(outs[i], rows) == gemm_rq(activations[:rows], weights, rq)
    if _has_rtl_hierarchy() and IO_DIV <= 4:
        assert len(probe.cycles) == BUF_ROWS + 6
        assert not probe.gaps(), probe.gaps()


# Buffer roles
@cocotb.test()
async def invalid_jobs(dut):
    """A job outside the buffer roles, or in place (r_buf = a_buf), is dropped with addr_err:
    nothing is queued or run."""
    acc = await setup(dut)
    rng = random.Random(12)
    bad = [Job(1, a, r, w) for a in range(NBUFS) for r in range(NBUFS) for w in range(NBUFS)]
    bad += [Job(1, a, r, 0, reuse_w=True) for a in range(NBUFS) for r in range(NBUFS)]
    bad = [job for job in bad if not job.valid()]
    assert len(bad) == 8**3 - 4 * 5 * 2 + 8**2 - 4 * 5
    # in place: one A bank as input and output, rejected even with a W bank or reuse_w
    in_place = [job for job in bad if job.a_buf == job.r_buf and job.a_buf in A_BUFS]
    assert len(in_place) == 4 * 8 + 4
    for job in bad:
        assert await acc.apb.write(CSR_JOB, job.word()) == 0
        assert await acc.events() == EV_ADDR_ERR, job
        assert await acc.status() == 0, job             # not queued, not busy, nothing done
        assert await acc.apb.write(CSR_EVENTS, EV_ADDR_ERR) == 0
    # reuse_w ignores w_buf
    w, a = random_matrix(rng, N), random_matrix(rng, 4)
    await acc.write_weights(W_BUFS[1], 2, w)
    await acc.write_matrix(A_BUFS[3], a)
    rq = random_rq(rng)
    await acc.push(Job(4, A_BUFS[3], R_BUFS[0], W_BUFS[1], 2), rq)
    await acc.push(Job(4, A_BUFS[3], A_BUFS[0], R_BUFS[1], reuse_w=True), rq)
    assert await acc.read_matrix(R_BUFS[0], 4) == gemm_rq(a, w, rq)
    assert await acc.read_matrix(A_BUFS[0], 4) == gemm_rq(a, w, rq)
    await acc.wait_idle()
    assert status_jobs_done(await acc.status()) == 2
    assert await acc.events() == EV_DONE


@cocotb.test()
async def port_roles(dut):
    """Each port reaches only its banks. Other writes are dropped and other reads return zeros,
    with addr_err; a read command on the weight port returns nothing."""
    acc = await setup(dut)
    rng = random.Random(11)
    w, a = random_matrix(rng, N), random_matrix(rng, 4)
    rq = random_rq(rng)
    await acc.write_weights(W_BUFS[0], 1, w)
    await acc.write_matrix(A_BUFS[2], a)
    assert not await acc.events() & EV_ADDR_ERR
    await acc.write_weights(W_BUFS[0], 1, random_matrix(rng, N), port="a")
    await acc.take_addr_err("W bank written on s_axis_a")
    await acc.write_matrix(A_BUFS[2], random_matrix(rng, 4), port="w")
    await acc.take_addr_err("A bank written on s_axis_w")
    assert await acc.read_matrix(A_BUFS[2], 4) == a, "s_axis_w wrote an A bank"
    await acc.push(Job(4, A_BUFS[2], R_BUFS[1], W_BUFS[0], 1), rq)
    exp = gemm_rq(a, w, rq)
    assert await acc.read_matrix(R_BUFS[1], 4) == exp, "s_axis_a wrote a W bank"
    for port in "aw":
        await acc.write_matrix(R_BUFS[1], random_matrix(rng, 4), port=port)
        await acc.take_addr_err(f"R bank written on s_axis_{port}")
    assert await acc.read_matrix(R_BUFS[1], 4) == exp, "the host wrote an R bank"
    assert await acc.host.read([buf_addr(W_BUFS[1], 0), buf_addr(W_BUFS[0], 17)]) == [0, 0]
    await acc.take_addr_err("W bank read")
    await acc.host.w.send([(buf_addr(A_BUFS[2], 0) | (3 << 32), 1)])
    for _ in range(40):
        await RisingEdge(dut.i_clk)
        assert not dut.m_axis_tvalid.value, "read command on s_axis_w answered"
    await acc.take_addr_err("read command on s_axis_w")
    # both ports still work
    w2 = random_matrix(rng, N)
    await acc.write_weights(W_BUFS[1], 3, w2)
    await acc.push(Job(4, A_BUFS[2], R_BUFS[0], W_BUFS[1], 3), rq)
    assert await acc.read_matrix(R_BUFS[0], 4) == gemm_rq(a, w2, rq)
    assert await acc.events() == EV_DONE


@cocotb.test()
async def weight_port_concurrency(dut):
    """Weight-port writes run at full rate alongside compute and activation-port traffic."""
    acc = await setup(dut)
    probe = FeedProbe(dut)
    rng = random.Random(13)
    slots = await acc.load_slots(rng, W_BUFS[0])
    a = random_matrix(rng, BUF_ROWS)
    await acc.write_matrix(A_BUFS[0], a)
    rq = random_rq(rng)
    outs = (R_BUFS[0], R_BUFS[1], A_BUFS[2], A_BUFS[3])
    for j in range(QUEUE):
        await acc.push(Job(BUF_ROWS, A_BUFS[0], outs[j], W_BUFS[0], j), rq)
    # while those run: every slot of the other W bank, and a new A in A1
    w_next = [random_matrix(rng, N) for _ in range(W_SLOTS)]
    a_next = random_matrix(rng, BUF_ROWS)
    t0 = now_cycles()

    async def timed(coro):
        await coro
        return now_cycles() - t0

    tw = cocotb.start_soon(timed(acc.host.write(
        ((buf_addr(W_BUFS[1], s * N + r), pack_row(v)) for s, w in enumerate(w_next) for r, v in enumerate(w)), "w")))
    ta = cocotb.start_soon(timed(acc.write_matrix(A_BUFS[1], a_next)))
    t_w, t_a = await tw, await ta
    fed = [c for c in probe.cycles if t0 <= c <= t0 + max(t_w, t_a)]
    dut._log.info(f"{BUF_ROWS} weight rows in {t_w} cycles and {BUF_ROWS} activation rows in {t_a} cycles, "
                  f"concurrently; {len(fed)} rows fed to the array meanwhile")
    assert t_w <= 2 * BUF_ROWS + 3 and t_a <= 2 * BUF_ROWS + 3, "host ports stalled"
    if _has_rtl_hierarchy():
        assert len(fed) > BUF_ROWS, "the array was not computing during the host writes"
    for j in range(QUEUE):
        assert await acc.read_matrix(outs[j], BUF_ROWS) == gemm_rq(a, slots[j], rq), f"job {j}"
    for s in range(W_SLOTS):
        await acc.push(Job(BUF_ROWS, A_BUFS[1], R_BUFS[s % 2], W_BUFS[1], s), rq)
        assert await acc.read_matrix(R_BUFS[s % 2], BUF_ROWS) == gemm_rq(a_next, w_next[s], rq), f"slot {s}"
