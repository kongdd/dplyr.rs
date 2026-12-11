#!/usr/bin/env python3
"""Compare first execution of two real-data workflows, excluding package and data loading."""
import argparse
import csv
import math
import shutil
import subprocess
import tempfile
from pathlib import Path
from statistics import median

from run import ENV, HERE, JULIA, once, output



def result(cmd, path):
    header, *rows = csv.reader(output(cmd, "verify", path).splitlines(), delimiter="\t")
    keys = 1 if path.stem == "airquality" else 2
    if keys == 1:
        return header, [(float(row[0]), *map(float, row[1:])) for row in rows]
    return header, [(*row[:keys], *map(float, row[keys:])) for row in rows]


def measure(workload, path, reps, label=None):
    label = label or workload
    r = ["Rscript", "--vanilla", HERE / "workflows.R", workload]
    julia = [*JULIA, HERE / "workflows.jl"]
    commands = [r, [*julia, "tidier", workload], [*julia, "dplyr", workload]]
    names = ["R dplyr", "TidierData.jl", "dplyr.jl"]
    header, expected = result(r, path)
    for name, cmd in zip(names[1:], commands[1:]):
        got_header, got = result(cmd, path)
        assert got_header == header and len(got) == len(expected), (workload, name, got_header)
        for a, b in zip(got, expected):
            assert len(a) == len(b) and all(
                x == y if isinstance(x, str) else math.isclose(x, y, rel_tol=1e-13)
                for x, y in zip(a, b)
            ), (workload, name, a, b)
    print(f"{label}: {len(expected)} groups; values and order match.", flush=True)
    results = [[] for _ in commands]
    for rep in range(reps):
        for i in range(len(commands)):
            j = (i + rep) % len(commands)
            results[j].append(once(commands[j], path))
    for name, cmd, results_for_engine in zip(names, commands, results):
        _, first, rss = zip(*results_for_engine)
        # The UDF workflow times individual calls, not batches of 20.
        warm_reps = max(41, reps) if workload == "mutate" else reps
        warm = output(cmd, "warm", path, warm_reps).splitlines()
        assert len(warm) == warm_reps
        print(f"| {label} | {name} | {median(first):.3f} | "
              f"{1000 * median(map(float, warm)):.3f} | {median(rss):.1f} |", flush=True)


def scale_flights(source, destination, copies):
    with source.open("rb") as inp, destination.open("wb") as out:
        out.write(inp.readline())
        start = inp.tell()
        for _ in range(copies):
            inp.seek(start)
            shutil.copyfileobj(inp, out)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--case", choices=("all", "flights", "mutate"), default="all")
    parser.add_argument("--reps", type=int, default=7)
    parser.add_argument("--flight-copies", type=int, nargs="+", default=[1])
    parser.add_argument("--fixtures", type=Path, help="use existing airquality.csv and flights.csv")
    args = parser.parse_args()
    if min(args.reps, *args.flight_copies) < 1:
        parser.error("reps and copy counts must be positive")
    with tempfile.TemporaryDirectory() as temp:
        scratch = Path(temp)
        fixtures = args.fixtures or scratch
        if args.fixtures is None:
            subprocess.run(["Rscript", "--vanilla", HERE / "workflows.R", "prepare", fixtures],
                           check=True, env=ENV)
        print("| 数据 | 实现 | 首次执行（ms） | 稳定执行（ms） | 进程峰值 RSS（MiB） |", flush=True)
        if args.case == "all":
            measure("airquality", fixtures / "airquality.csv", args.reps)
        flights = fixtures / "flights.csv"
        if args.case != "mutate":
            for copies in args.flight_copies:
                path = flights
                if copies != 1:
                    path = scratch / f"flights-{copies}.csv"
                    scale_flights(flights, path, copies)
                measure("flights", path, args.reps, f"flights ×{copies}")
        if args.case == "mutate":
            measure("mutate", flights, args.reps)
