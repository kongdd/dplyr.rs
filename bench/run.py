#!/usr/bin/env python3
"""Compare one dplyr pipeline in three runtimes. Python stdlib; macOS/Linux."""
import argparse
import csv
import io
import math
import os
from array import array
from pathlib import Path
from statistics import median
import subprocess
import sys
import tempfile
from time import perf_counter

HERE = Path(__file__).resolve().parent
ENV = dict(os.environ, JULIA_NUM_THREADS="1", POLARS_MAX_THREADS="1", OPENBLAS_NUM_THREADS="1", OMP_NUM_THREADS="1")
JULIA = ["julia", "--startup-file=no", "--threads=1", f"--project={HERE}"]
ENGINES = {
    "R dplyr": ["Rscript", "--vanilla", HERE / "dplyr.R"],
    "TidierData.jl": [*JULIA, HERE / "tidierdata.jl"],
    "dplyr.jl": [*JULIA, HERE / "dplyr.jl"],
}


def fixture(path, rows):
    with path.open("wb") as f:
        for value in (lambda i: i // 8 % 200, lambda i: math.nan if i % 17 == 0 else (13 * i % 701) / 4):
            for start in range(0, rows, 65536):
                array("d", (value(i) for i in range(start, min(start + 65536, rows)))).tofile(f)
    return path


def output(cmd, mode, path, reps=1):
    return subprocess.check_output([*cmd, mode, path, str(reps)], env=ENV, text=True)


def table(cmd, path):
    reader = csv.DictReader(io.StringIO(output(cmd, "verify", path)), delimiter="\t")
    assert reader.fieldnames == ["site", "Q_mean", "count"], reader.fieldnames
    return [(float(r["site"]), float(r["Q_mean"]), int(r["count"])) for r in reader]


def once(cmd, path):
    start = perf_counter()
    with subprocess.Popen([*cmd, "cold", path, "1"], env=ENV, stdout=subprocess.DEVNULL) as p:
        _, status, usage = os.wait4(p.pid, 0)
        p.returncode = os.waitstatus_to_exitcode(status)
        if p.returncode:
            raise subprocess.CalledProcessError(p.returncode, p.args)
    rss = usage.ru_maxrss / (1048576 if sys.platform == "darwin" else 1024)
    return (perf_counter() - start) * 1000, rss


def benchmark(directory, rows, reps, engines):
    small, large = (fixture(directory / f"{n}.bin", n) for n in (100, rows))
    for path in (small, large):
        ref = table(engines["R dplyr"], path)
        for name, cmd in engines.items():
            if name == "R dplyr":
                continue
            result = table(cmd, path)
            assert len(ref) == len(result), name
            for (k, v, n), (k2, v2, n2) in zip(ref, result):
                assert k == k2 and n == n2 and math.isclose(v, v2, rel_tol=0, abs_tol=1e-12), (name, k, k2, v, v2)
    print(f"Parity passed: 100 and {rows:,} rows. Timings are medians of {reps}.", flush=True)
    names = list(engines)
    cold = {name: [] for name in names}
    for i in range(reps):
        start = i % len(names)
        for name in names[start:] + names[:start]:
            cold[name].append(once(engines[name], large))
    print("| 实现 | 首次运行 ms | 稳定运行 ms | 首次峰值 RSS MiB |", flush=True)
    print("|---|---:|---:|---:|", flush=True)
    for name, cmd in engines.items():
        warm = [float(x) for x in output(cmd, "warm", large, reps).splitlines()]
        assert len(warm) == reps
        elapsed, rss = zip(*cold[name])
        print(f"| {name} | {median(elapsed):.1f} | {1000*median(warm):.1f} | {median(rss):.1f} |", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rows", type=int, default=1_000_000)
    parser.add_argument("--reps", type=int, default=7)
    parser.add_argument("--sysimage", type=Path, help="also run dplyr.jl with a Julia system image")
    args = parser.parse_args()
    if min(args.rows, args.reps) < 1:
        parser.error("--rows and --reps must be positive")
    engines = ENGINES.copy()
    if args.sysimage:
        image = args.sysimage.resolve(strict=True)
        engines["dplyr.jl + sysimage"] = [*JULIA, "-J", image, HERE / "dplyr.jl"]
    with tempfile.TemporaryDirectory() as work:
        benchmark(Path(work), args.rows, args.reps, engines)
