# Bus models for APB4 slave and host buffer ports
from __future__ import annotations

from collections import deque

import cocotb
from cocotb.triggers import Event, FallingEdge, ReadOnly, RisingEdge


class ApbClock:
    """Drives i_pclken, high in the i_clk cycle before each APB clock edge (every div cycles)."""

    def __init__(self, dut, div: int):
        self.dut, self.div = dut, div
        dut.i_pclken.value = int(div == 1)
        cocotb.start_soon(self._run())

    async def _run(self):
        n = 0
        while True:
            await FallingEdge(self.dut.i_clk)
            n = (n + 1) % self.div
            self.dut.i_pclken.value = int(n == 0)

    async def edge(self, count: int = 1):
        """The next count-th enabled i_clk edge."""
        while count:
            await RisingEdge(self.dut.i_clk)
            count -= int(self.dut.i_pclken.value)

    async def drive(self):
        """The falling i_clk edge after the next APB clock edge."""
        await self.edge()
        await FallingEdge(self.dut.i_clk)


class ApbMaster:
    def __init__(self, dut, clock: ApbClock):
        self.dut, self.clock = dut, clock
        self._idle()

    def _idle(self):
        for sig in ("i_psel", "i_penable", "i_pwrite", "i_paddr", "i_pwdata", "i_pstrb"):
            getattr(self.dut, sig).value = 0

    async def _transfer(self, addr: int, write: bool, data: int = 0, strb: int = 0xF) -> tuple[int, int]:
        d = self.dut
        await self.clock.drive()                     # setup phase
        d.i_psel.value = 1
        d.i_pwrite.value = int(write)
        d.i_paddr.value = addr & 0xFFFF_FFFF
        d.i_pwdata.value = data & 0xFFFF_FFFF
        d.i_pstrb.value = strb if write else 0
        await self.clock.drive()                     # access phase
        d.i_penable.value = 1
        await ReadOnly()
        while not d.o_pready.value:
            await self.clock.drive()
            await ReadOnly()
        result = int(d.o_prdata.value), int(d.o_pslverr.value)
        await self.clock.drive()                     # transfer completed on the rising edge
        self._idle()
        return result

    async def write(self, addr: int, data: int, strb: int = 0xF) -> int:
        """Returns PSLVERR."""
        return (await self._transfer(addr, True, data, strb))[1]

    async def read(self, addr: int) -> tuple[int, int]:
        """Returns (PRDATA, PSLVERR)."""
        return await self._transfer(addr, False)


class _Channel:
    """valid/ready driver: beats queued by any caller go out back to back while ready is high."""

    def __init__(self, clock, valid, ready, fields):
        self.clock, self.valid, self.ready, self.fields = clock, valid, ready, fields
        self.queue: deque = deque()               # (field values, Event or None)
        valid.value = 0
        for f in fields:
            f.value = 0
        cocotb.start_soon(self._run())

    async def _run(self):
        current = None
        while True:
            await FallingEdge(self.clock)
            if current is None and self.queue:
                current = self.queue.popleft()
                for f, v in zip(self.fields, current[0]):
                    f.value = v
            self.valid.value = int(current is not None)
            await ReadOnly()
            accepted = current is not None and bool(self.ready.value)
            await RisingEdge(self.clock)
            if accepted:
                if current[1] is not None:
                    current[1].set()
                current = None

    async def send(self, beats) -> None:
        """Queue every beat; return once the last one has been accepted."""
        done = None
        for values in beats:
            done = Event()
            self.queue.append((values, done))
        if done is not None:
            await done.wait()


class HostPort:
    """s_axis_a carries activation writes and read commands, answered on m_axis; s_axis_w carries
    weight writes. port_of(addr) picks the port for each written row."""

    def __init__(self, dut, clock, port_of=lambda addr: "a"):
        self.dut, self.clock, self.port_of = dut, clock, port_of
        self.a = _Channel(clock, dut.s_axis_a_tvalid, dut.s_axis_a_tready,
                          (dut.s_axis_a_tdata, dut.s_axis_a_tlast))
        self.w = _Channel(clock, dut.s_axis_w_tvalid, dut.s_axis_w_tready,
                          (dut.s_axis_w_tdata, dut.s_axis_w_tlast))
        dut.m_axis_tready.value = 1
        self.responses = deque()
        cocotb.start_soon(self._monitor())

    async def _monitor(self):
        d = self.dut
        stalled = None
        while True:
            await FallingEdge(self.clock)
            await ReadOnly()
            if not d.i_rstn.value:
                stalled = None
                continue
            valid = bool(d.m_axis_tvalid.value)
            beat = (int(d.m_axis_tdata.value), int(d.m_axis_tlast.value)) if valid else None
            if stalled is not None:
                assert beat == stalled, "output changed under backpressure"
            stalled = beat if not d.m_axis_tready.value else None
            await RisingEdge(self.clock)
            if beat is not None and stalled is None and d.i_rstn.value:
                self.responses.append(beat)

    @staticmethod
    def bursts(beats, port_of=lambda addr: "a"):
        group = []
        for addr, data in beats:
            if group and (len(group) == 64 or addr != group[-1][0] + 16 or addr >= 8192 or addr % 16
                          or port_of(addr) != port_of(group[-1][0])):
                yield group
                group = []
            group.append((addr, data))
        if group:
            yield group

    async def write(self, beats, port: str | None = None):
        """One packet per burst on port, or on port_of(addr); the two ports send concurrently."""
        route = self.port_of if port is None else (lambda addr: port)
        packets = {"a": [], "w": []}
        for group in self.bursts(beats, route):
            packet = packets[route(group[0][0])]
            packet.append((group[0][0], 0))
            for i, (_, data) in enumerate(group):
                packet.extend([(data & ((1 << 64)-1), 0), (data >> 64, int(i == len(group)-1))])
        sends = [cocotb.start_soon(getattr(self, p).send(beats)) for p, beats in packets.items() if beats]
        for send in sends:
            await send

    async def read(self, addrs):
        groups = list(self.bursts((a, None) for a in addrs))
        assert not self.responses
        await self.a.send((g[0][0] | ((len(g)-1) << 32), 1) for g in groups)
        return await self.receive([len(g) for g in groups])

    async def receive(self, lengths):
        result = []
        for length in lengths:
            for i in range(length):
                for _ in range(4096):
                    if len(self.responses) >= 2:
                        break
                    await RisingEdge(self.clock)
                else:
                    raise TimeoutError("missing AXIS response")
                lo, low_last = self.responses.popleft()
                hi, high_last = self.responses.popleft()
                assert not low_last and high_last == (i == length-1)
                result.append(lo | (hi << 64))
        return result
