# Design parameters read from rtl/array_pkg.sv
from __future__ import annotations
import os
import re
from pathlib import Path

PKG_FILE = Path(__file__).resolve().parents[3] / "rtl" / "array_pkg.sv"


def _clog2(value: int) -> int:
    return (int(value) - 1).bit_length()


def load(path: Path = PKG_FILE) -> dict[str, int]:
    text = re.sub(r"//.*", "", path.read_text())
    defines = dict(re.findall(r"`define\s+(\w+)\s+(\S+)", text))
    defines.update({k: os.environ[k] for k in defines if k in os.environ})
    text = re.sub(r"`(\w+)", lambda m: defines.get(m.group(1), m.group(0)), text)
    env: dict[str, object] = {"clog2": _clog2}
    for name, expr in re.findall(r"localparam\s+int\s+(\w+)\s*=\s*([^;]+);", text):
        expr = expr.replace("$clog2", "clog2").replace("/", "//")
        env[name] = int(eval(expr, {"__builtins__": {}}, env))  # noqa: S307 - our own package file
    env.pop("clog2")
    return {k[2:] if k.startswith("p_") else k: v for k, v in env.items()}  # type: ignore[misc]


P = load()
