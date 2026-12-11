#!/usr/bin/env python3
"""Compare first execution of two real-data workflows, excluding package and data loading."""
import csv
import math
import subprocess
import tempfile
from pathlib import Path
from statistics import median

from run import ENV, HERE, JULIA, once, output


REPS = 7


def result(cmd, path):
    header, *rows = csv.reader(output(cmd, "verify", path).splitlines(), delimiter="\t")
    keys = 1 if path.stem == "airquality" else 2
    if keys == 1:
        return header, [(float(row[0]), *map(float, row[1:])) for row in rows]
    return header, [(*row[:keys], *map(float, row[keys:])) for row in rows]


def measure(directory, workload):
    path = directory / f"{workload}.csv"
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
    print(f"{workload}: {len(expected)} groups; values and order match.", flush=True)
    results = [[] for _ in commands]
    for rep in range(REPS):
        for i in range(len(commands)):
            j = (i + rep) % len(commands)
            results[j].append(once(commands[j], path))
    for name, cmd, results_for_engine in zip(names, commands, results):
        _, first, rss = zip(*results_for_engine)
        warm = output(cmd, "warm", path, REPS).splitlines()
        assert len(warm) == REPS
        print(f"| {workload} | {name} | {median(first):.3f} | "
              f"{1000 * median(map(float, warm)):.3f} | {median(rss):.1f} |", flush=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        directory = Path(temp)
        subprocess.run(["Rscript", "--vanilla", HERE / "workflows.R", "prepare", directory],
                       check=True, env=ENV)
        print("| 数据 | 实现 | 首次执行（ms） | 稳定执行（ms） | 进程峰值 RSS（MiB） |", flush=True)
        for name in ("airquality", "flights"):
            measure(directory, name)
