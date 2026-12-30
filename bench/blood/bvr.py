"""Compare the 13 ports in rows.mori with Blood's own BVR suite."""

import argparse
import json
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from compare import HERE, MORI, measure

ROWS = (
    "vec_sum_i64", "vec_push", "vec_index_write", "vec_sort_u64", "heapsort",
    "particles", "hashmap", "closure_hof_chain", "fails_propagate",
    "service_dispatch", "map_insert_u64", "map_count_words", "str_join",
)
UNITS_NS = {
    "ns": 1, "us": 1_000, "ms": 1_000_000, "s": 1_000_000_000,
    "m": 60_000_000_000, "h": 3_600_000_000_000,
}


def build(tmp, source, blood):
    # BVR is outside Blood's default workspace. Supply just its manifest and
    # local dependencies, leaving both the checkout and the kernels untouched.
    for member in ("bench/bvr", "pkg/tls", "pkg/verify"):
        shutil.copytree(source / member, tmp / member)
    (tmp / "workspace.blood").write_text(
        'Workspace { members: ["bench/bvr", "pkg/tls", "pkg/verify"] }\n'
    )
    (tmp / "bench/bvr/package.blood").write_text(
        'Package {\n    name: "bench.bvr"\n    ffi: Ffi {}\n'
        '    entry: "bench.bvr.suite.main"\n    deps: [Dep { name: "tls", caps: [.Fs] }]\n}\n'
    )
    subprocess.run(
        [MORI, "build", "--release", HERE.parent / "rows.mori", "-o", tmp / "rows"],
        env={**os.environ, "MORI_CACHE_DIR": str(tmp / "cache")}, check=True,
    )
    subprocess.run(
        [blood, "build", "--release", "bench.bvr.suite.main", "-o", tmp / "bvr"],
        cwd=tmp, check=True,
    )


def trial_for(tmp, name, checksum):
    env = {
        **os.environ, "MORI_THREADS": "1", "BLOOD_THREADS": "1",
        "BVR_SUMS": str(tmp / "bench/bvr/sums.tsv"),
    }

    def trial(lang, _):
        # Both programs report the median of five runs inside the process.
        cmd = [tmp / "rows", name] if lang == "Mori" else [tmp / "bvr", "--only", name]
        out = subprocess.check_output(cmd, cwd=tmp, env=env, text=True, timeout=120)
        fields = out.split()
        if lang == "Mori" and len(fields) == 3 and fields[:2] == [name, checksum]:
            duration = re.fullmatch(r"(\d+)(ns|us|ms|s|m|h)", fields[2])
            if duration:
                return int(duration[1]) * UNITS_NS[duration[2]] / 1e6
        if lang == "Blood" and len(fields) == 8 and fields[:3] == ["ROW", name, checksum]:
            return int(fields[3]) / 1e6
        raise ValueError(f"{lang}: expected {name} checksum {checksum}, got {out!r}")

    return trial


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="root of the matching Blood source tree")
    parser.add_argument("--blood", default="blood", help="Blood executable")
    parser.add_argument("--row", choices=ROWS, help="run just this row")
    parser.add_argument("--runs", type=int, default=21, help="pairs after one warm-up pair")
    parser.add_argument("--samples", type=Path, help="save per-process medians in milliseconds")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    rows = (args.row,) if args.row else ROWS
    binary = shutil.which(args.blood)
    if not binary:
        parser.error(f"cannot find Blood executable {args.blood!r}")
    blood = Path(binary).absolute()
    versions = {
        "Mori": subprocess.check_output([MORI, "version"], text=True).strip(),
        "Blood": subprocess.check_output([blood, "--version"], text=True).strip(),
    }
    print(*versions.values(), sep="\n", flush=True)
    sums = (args.source / "bench/bvr/sums.tsv").read_text().splitlines()
    expected = dict(line.split("\t") for line in sums if line and not line.startswith("#"))
    if not set(rows).issubset(expected):
        parser.error("missing rows in bench/bvr/sums.tsv")
    rng = random.Random(912)
    results = {}
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        build(tmp, args.source, blood)
        print(f"{'Median in-process time (ms)':<32} {'Mori':>9} {'Blood':>9} {'M/B':>9}")
        for name in rows:
            results[name] = measure(name, args.runs, rng, trial_for(tmp, name, expected[name]))
    if args.samples:
        report = {
            "versions": versions, "checksums": {k: expected[k] for k in rows},
            "medians_of_five_ms": results,
        }
        args.samples.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
