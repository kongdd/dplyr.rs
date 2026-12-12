"""Run the compiled station_peaks example on the same Q3 input as session.py."""

import csv
import os
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path

from session import fixture, reference


def compare(binary, tmp):
    source = tmp / "flow.csv"
    output = tmp / "out.csv"
    data = fixture(source)
    source.write_text("site,year,flow\n" + source.read_text())
    names, rows = reference(data, 2, 990)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["run", "dplyr_ns", "polars_ns"])
    for run in range(1, 9):
        samples = subprocess.check_output(
            [binary, source, output], env=dict(os.environ, POLARS_MAX_THREADS="1"), text=True
        )
        with output.open() as stream:
            reader = csv.reader(stream)
            if next(reader) != names or [tuple(map(float, r)) for r in reader] != rows:
                raise ValueError("Rust output differs from reference")
        output.unlink()
        times = {"dplyr": [], "polars": []}
        for _, engine, ns in csv.reader(samples.splitlines()):
            times[engine].append(int(ns))
        if any(len(s) != 42 for s in times.values()):
            raise ValueError("Unexpected timing count")
        writer.writerow([run, *(statistics.median(s) for s in times.values())])


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        compare(sys.argv[1], Path(directory))
