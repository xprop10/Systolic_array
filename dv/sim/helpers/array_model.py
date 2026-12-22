"""Golden model, CSR map and buffer layout for array_top (geometry from array_pkg.sv)."""
from __future__ import annotations

import random
from dataclasses import dataclass
from typing import Sequence

from helpers.generic import pack_lanes, unpack_lanes, wrap_signed
from helpers.params import P

N, DW, ACC_W = P["N"], P["DW"], P["ACC_W"]
ROW_BYTES, BUF_ROWS, NBUFS = P["row_bytes"], P["buf_rows"], P["nbufs"]
W_SLOTS, QUEUE = P["w_slots"], P["job_queue"]
HOST_ADDR_W = P["host_addr_w"]

# Fixed buffer roles (array_pkg.sv): A activations and loop-back results, W weights, R results.
A_BUFS = range(0, P["a_bufs"])
W_BUFS = range(P["w_base"], P["w_base"] + P["w_bufs"])
R_BUFS = range(P["r_base"], P["r_base"] + P["r_bufs"])

# CSR map (csr/accelerator.rdl)
CSR_CTRL, CSR_STATUS, CSR_JOB, CSR_RQ, CSR_EVENTS = 0x00, 0x04, 0x08, 0x0C, 0x10
CTRL_IRQ_EN = 1 << 0
STATUS_BUSY, STATUS_FULL = 1 << 0, 1 << 1
EV_DONE, EV_ADDR_ERR, EV_OVERFLOW = 1 << 0, 1 << 1, 1 << 2
RQ_RESET = 1                                  # mult = 1, shift = 0, zp = 0

INT8_CORNERS = (-128, -127, -65, -64, -1, 0, 1, 63, 64, 126, 127)


def status_queued(status: int) -> int:
    return (status >> 4) & 0x7


def status_jobs_done(status: int) -> int:
    return (status >> 8) & 0xFF


def buf_addr(buf: int, row: int) -> int:
    """Host byte address of one buffer row."""
    return (buf * BUF_ROWS + row) * ROW_BYTES


def addr_buf(addr: int) -> int:
    return addr // (BUF_ROWS * ROW_BYTES)


def port_of(addr: int) -> str:
    """The host port that writes this address: 'w' for the W banks, else 'a'."""
    return "w" if addr_buf(addr) in W_BUFS else "a"


def pack_row(values: Sequence[int]) -> int:
    return pack_lanes(values, DW)


def unpack_row(word: int) -> list[int]:
    return unpack_lanes(word, N, DW)


@dataclass(frozen=True)
class Rq:
    mult: int = 1
    shift: int = 0
    zp: int = 0

    def word(self) -> int:
        return self.mult | (self.shift << 16) | ((self.zp & 0xFF) << 24)

    def apply(self, acc: int) -> int:
        """INT8 requantisation, bit-exact with array_pkg::requant (Python >> is an arithmetic shift)."""
        rnd = (1 << (self.shift - 1)) if self.shift else 0
        return max(-128, min(127, ((acc * self.mult + rnd) >> self.shift) + self.zp))


@dataclass(frozen=True)
class Job:
    rows: int                 # M
    a_buf: int
    r_buf: int
    w_buf: int = W_BUFS[0]
    w_slot: int = 0
    reuse_w: bool = False

    def word(self) -> int:
        return ((self.rows - 1) | (self.a_buf << 8) | (self.r_buf << 12) | (self.w_buf << 16)
                | (self.w_slot << 20) | (int(self.reuse_w) << 24))

    def valid(self) -> bool:
        """A job reads an A bank, writes another A or an R bank, and loads W from a W bank unless reuse_w."""
        return (self.a_buf in A_BUFS and (self.r_buf in A_BUFS or self.r_buf in R_BUFS)
                and self.r_buf != self.a_buf and (self.reuse_w or self.w_buf in W_BUFS))


def gemm(a: Sequence[Sequence[int]], w: Sequence[Sequence[int]], acc_w: int = ACC_W) -> list[list[int]]:
    """C = A x W with the array's fixed-width signed wraparound."""
    k_dim = len(w)
    return [[wrap_signed(sum(row[k] * w[k][c] for k in range(k_dim)), acc_w) for c in range(len(w[0]))]
            for row in a]


def gemm_rq(a, w, rq: Rq) -> list[list[int]]:
    return [[rq.apply(v) for v in row] for row in gemm(a, w)]


def random_matrix(rng: random.Random, rows: int, cols: int = N, corner_frac: float = 0.25) -> list[list[int]]:
    """Signed int8 values, biased towards the extremes that break Booth/sign-extension bugs."""
    def val() -> int:
        return rng.choice(INT8_CORNERS) if rng.random() < corner_frac else rng.randint(-128, 127)
    return [[val() for _ in range(cols)] for _ in range(rows)]


def random_rq(rng: random.Random) -> Rq:
    """A scale of roughly 2^-7..2^-10: maps typical 16-term int8 dot products into int8, some saturating."""
    return Rq(mult=rng.randint(1 << 14, 0xFFFF), shift=rng.randint(21, 25), zp=rng.randint(-32, 32))
