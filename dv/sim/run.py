#!/usr/bin/env python3
"""
cocotb benches on Verilator.
  dv/sim/run.py                        every run in RUNS, three at a time, one summary line each
  dv/sim/run.py pe array_top           just these, output on the terminal
  dv/sim/run.py pe --waves             also dump build/sim/pe/dump.vcd
  dv/sim/run.py systolic_array -D ARRAY_TILE=8
  dv/sim/run.py --gl CELLS a.v b.v     test_array_top on gate-level netlists, CELLS = stdcell models dir
"""
import argparse
import os
import re
import signal
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "build" / "sim"
CLKGATE = ROOT / "dv" / "sim" / "openroad_clkgate.sv"
SRAM = [ROOT / "ip" / "fakeram" / f"sram_sp_128x64{suffix}.v" for suffix in ("", "_b4")]
# name: (top, defines[, parameters]); axis_host_a and axis_host_w use array_top's port masks
RUNS = {
    "axis_host": ("axis_host", {}),
    "axis_host_a": ("axis_host", {}, {"WR_MASK": 0x0F, "RD_MASK": 0xCF}),
    "axis_host_w": ("axis_host", {}, {"WR_MASK": 0x30, "RD_MASK": 0x00}),
    "pe": ("pe", {}),
    "systolic_array": ("systolic_array", {}),
    "array_top": ("array_top", {}),
    "array_top_io1": ("array_top", {"IO_DIV": 1}),
    "array_top_io3": ("array_top", {"IO_DIV": 3}),
    "systolic_array_t1": ("systolic_array", {"ARRAY_TILE": 1}),
    "systolic_array_t2": ("systolic_array", {"ARRAY_TILE": 2}),
    "systolic_array_t16": ("systolic_array", {"ARRAY_TILE": 16}),
}
PARALLEL = 3
GL_LIMIT = 900     # seconds for the gate-level tests, which take about 40


def rtl_files():
    lines = (line.split("#")[0].strip() for line in (ROOT / "rtl" / "files.f").read_text().splitlines())
    return [ROOT / line for line in lines if line]


def plain_flop(m):
    """The library's flops are tables, which race in Verilator: the same flop as an always block."""
    name = m.group(1)
    if name.startswith("DFFHQN"):
        return (f"module {name} (output reg QN, input D, CLK);\n"
                "  always @(posedge CLK) QN <= ~D;\nendmodule")
    if name.startswith("DFFASRHQN"):
        return (f"module {name} (output reg QN, input D, RESETN, SETN, CLK);\n"
                "  always @(posedge CLK or negedge RESETN or negedge SETN)\n"
                "    if (!RESETN) QN <= 1; else if (!SETN) QN <= 0; else QN <= ~D;\nendmodule")
    return m.group(0)


def simulate(name, top, defines, sources, waves=False, build_jobs=4, parameters=None, limit=0):
    """Build and run one bench; True when every test passed. Parameters are also in the bench's env.
    limit: seconds the tests may take, 0 for no limit."""
    import cocotb_tools.runner as cr
    sys.path[:0] = [str(ROOT / "dv" / "sim" / "tb"), str(ROOT / "dv" / "sim")]  # the runner hands sys.path to the bench
    cr.MAX_PARALLEL_BUILD_JOBS = build_jobs
    build = BUILD / name
    (build / "results.xml").unlink(missing_ok=True)
    runner = cr.get_runner("verilator")
    args = ["--timing", "--assert", "-Wno-fatal"]
    if not waves and top in ("array_top", "systolic_array"):
        args.extend(["--no-public-flat-rw", "--public-depth", "1"])
    parameters = parameters or {}
    runner.build(sources=sources, hdl_toplevel=top, defines=defines, parameters=parameters, build_dir=build,
                 waves=waves, build_args=args)
    signal.signal(signal.SIGALRM, lambda *_: sys.exit(f"{name}: no result after {limit} s, a test hangs"))
    signal.alarm(limit)
    runner.test(test_module=f"test_{top}", hdl_toplevel=top, build_dir=build, waves=waves,
                extra_env={k: str(v) for k, v in (defines | parameters).items()})
    signal.alarm(0)
    tests, failed = cr.get_results(build / "results.xml")
    return tests > 0 and failed == 0


def build_flags(name, extra):
    """Defines for one run: extra, plus ARRAY_NO_CAPTURE for array_top unless ARRAY_CAPTURE=1."""
    flags = dict(extra)
    if RUNS[name][0] == "array_top":
        capture = os.environ.get("ARRAY_CAPTURE", "0")
        if capture not in ("0", "1"):
            sys.exit("ARRAY_CAPTURE must be 0 or 1")
        if capture == "0":
            flags.setdefault("ARRAY_NO_CAPTURE", "1")
    return flags


def build_name(name, flags):
    return name + "".join(f".{k}-{v}" for k, v in flags.items())


def summary(name):
    """'TESTS=n PASS=p FAIL=f' from the run's results.xml."""
    from cocotb_tools.runner import get_results
    try:
        tests, failed = get_results(BUILD / build_name(name, build_flags(name, {})) / "results.xml")
    except Exception:
        return None
    return f"TESTS={tests} PASS={tests - failed} FAIL={failed}"


def run_all():
    """Every run in a child process, PARALLEL at a time, output to build/sim/<run>.log."""
    BUILD.mkdir(parents=True, exist_ok=True)

    def child(name):
        with open(BUILD / f"{name}.log", "w") as log:
            return subprocess.run([sys.executable, __file__, name], stdout=log, stderr=subprocess.STDOUT).returncode

    with ThreadPoolExecutor(PARALLEL) as pool:
        ok = not any(list(pool.map(child, RUNS)))
    for name in RUNS:
        print(f"  {name:20} {summary(name) or 'BUILD/RUN ERROR'}")
    print("RESULT: PASS" if ok else f"RESULT: FAIL (logs in {BUILD})")
    return ok


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("runs", nargs="*", help=f"from: {' '.join(RUNS)}")
    p.add_argument("--waves", action="store_true")
    p.add_argument("-D", dest="defines", action="append", default=[], metavar="NAME=VALUE")
    p.add_argument("--gl", nargs="+", metavar="PATH", help="stdcell models dir, then netlists")
    a = p.parse_args()

    if a.gl:
        cells = sorted(f for f in Path(a.gl[0]).glob("*.v") if f.name != "dff.v")
        text = re.sub(r"^module (\w+)\b.*?^endmodule", plain_flop, "".join(f.read_text() for f in cells),
                      flags=re.S | re.M)
        # All threshold variants share the same functional model.
        rvt, lvt = (BUILD / "gl" / f"{vt}_cells.v" for vt in ("rvt", "lvt"))
        rvt.parent.mkdir(parents=True, exist_ok=True)
        rvt.write_text(text)
        lvt.write_text(text.replace("_ASAP7_75t_R", "_ASAP7_75t_L").replace("altos_", "altos_l_"))
        sources = [rvt, lvt] + [Path(n).resolve() for n in a.gl[1:]] + SRAM
        return simulate("gl", "array_top", {"FUNCTIONAL": 1}, sources, a.waves, build_jobs=2, limit=GL_LIMIT)
    if not a.runs:
        return run_all()

    extra = dict(d.split("=", 1) for d in a.defines)
    ok = True
    for name in a.runs:
        if name not in RUNS:
            p.error(f"unknown run {name}; runs: {' '.join(RUNS)}")
        top, defines, *parameters = RUNS[name]
        flags = build_flags(name, extra)
        ok &= simulate(build_name(name, flags), top, defines | flags, rtl_files() + [CLKGATE, *SRAM], a.waves,
                       parameters=parameters[0] if parameters else None)
    return ok


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
