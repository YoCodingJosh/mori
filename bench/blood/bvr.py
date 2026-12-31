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
from statistics import median

from compare import HERE, MORI, collect

ROWS = (
    "vec_sum_i64", "vec_push", "vec_index_write", "vec_sort_u64", "heapsort",
    "particles", "hashmap", "closure_hof_chain", "fails_propagate",
    "service_dispatch", "map_insert_u64", "map_count_words", "str_join",
)
UNITS_NS = {
    "ns": 1, "us": 1_000, "ms": 1_000_000, "s": 1_000_000_000,
    "m": 60_000_000_000, "h": 3_600_000_000_000,
}


def irregular_keys(source, target, permuted=False, width=4096, changing=False):
    """Vary the gap between keys while preserving the length + lookup checksum."""
    # An odd multiplier permutes each power-of-two block. Varying it changes
    # the order without changing the key set. Read the key written at offset
    # 5 of the last block, so 256 + 3845 still gives 4096 + 5.
    factor = f"(2053 + 2 * (i / {width}))" if changing else "2053"
    last_factor = 2053 + 2 * (4096 // width - 1) if changing else 2053
    index = f"((i * {factor}) % {width})" if permuted else "i"
    lookup_index = (5 * last_factor) % width if permuted else 5
    rewrite_keys(source, target, index, lookup_index)


def nonlinear_keys(source, target):
    """Change the distance between successive positions within each pass."""
    # For pass t, f(i) = 2053*i + 2*t*i*i permutes the residues mod 256.
    # f(i)-f(j) is i-j times an odd number. Use offset 5 of pass 15.
    index = "((i * 2053 + 2 * (i / 256) * i * i) % 256)"
    rewrite_keys(source, target, index, (5 * 2053 + 2 * 15 * 5 * 5) % 256)


def shuffled_keys(source, target):
    """Shuffle each pass once per timed call, reusing the order across maps."""
    # Both ports use the same wrapping 64-bit LCG and Fisher–Yates swaps.
    # Read offset 5 of the final pass to keep the length + lookup checksum.
    if source.suffix == ".mori":
        start = "fn map_insert(_ n: Int) -> UInt64 {\n"
        total = "  var total = 0\n"
        setup = """  var order = (0..<4096).map { i -> i % 256 }
  var seed: UInt64 = 912
  for block in 0..<16 {
    for j in 0..<255 {
      seed = lcg(seed)
      let a = block * 256 + 255 - j
      let b = block * 256 + seed.shr(32).to_int() % (256 - j)
      let tmp = order[a]
      order[a] = order[b]
      order[b] = tmp
    }
  }
"""
        check = "  let check = order[3845]\n"
        write = "      m[(i + p) * 2654435761] = i"
        read = "      let j = order[i]\n"
    else:
        start = "pub fn row_std_map_insert_u64(n: u64) -> u64 {\n"
        total = "    let sum: u64 = 0;\n"
        setup = """    let order: std.Vec<u64> = std.Vec.with_capacity<u64>(4096);
    for i: u64 in 0..4096 { order.push(i % 256) };
    let seed: u64 = 912;
    for block: u64 in 0..16 {
        for j: u64 in 0..255 {
            let r: u64 = lcg_raw(mut seed);
            let a: u64 = block * 256 + 255 - j;
            let b: u64 = block * 256 + (r >> 32) % (256 - j);
            let tmp: u64 = order[a];
            order[a] = order[b];
            order[b] = tmp
        }
    };
"""
        check = "    let check: u64 = order[3845];\n"
        write = "            m.insert((i + p) * 2654435761, i)"
        read = "            let j: u64 = order[i];\n"
    text = source.read_text()
    for old, new in ((start + total, start + setup + total + check),
                     (write, read + write.replace("i + p", "j * j + p")),
                     ("(p + 5) * 2654435761", "(p + check * check) * 2654435761")):
        if text.count(old) != 1:
            raise ValueError(f"expected one {old!r} in {source}")
        text = text.replace(old, new)
    target.write_text(text)


def rewrite_keys(source, target, index, lookup_index):
    text = source.read_text()
    for old, new in (("(i + p)", f"({index} * {index} + p)"),
                     ("(p + 5)", f"(p + {lookup_index**2})")):
        expression = old + " * 2654435761"
        if text.count(expression) != 1:
            raise ValueError(f"expected one {expression!r} in {source}")
        text = text.replace(expression, new + " * 2654435761")
    target.write_text(text)


def set_checksum(suite, row, checksum):
    sums = suite.with_name("sums.tsv")
    updated, count = re.subn(rf"^{row}\t\d+$", f"{row}\t{checksum}", sums.read_text(), flags=re.M)
    if count != 1:
        raise ValueError(f"expected one {row} checksum")
    sums.write_text(updated)


def random_writes(rows, suite, target, width):
    """Write five million values to one map and check all the final values in key order."""
    mori = f"""fn map_insert(_ n: Int) -> UInt64 {{
  var m: Map[Int, Int] = %{{}}
  var seed: UInt64 = 912
  for i in 0..<n {{
    seed = lcg(seed)
    let key = seed.shr(32).to_int() % {width}
    m[key] = i + 1
  }}
  var h = UInt64.from(m.length())
  for k in 0..<{width} {{
    h = fold(h, UInt64.from(m.get(k) ?? 0))
  }}
  h
}}"""
    blood = f"""pub fn row_std_map_insert_u64(n: u64) -> u64 {{
    let m: std.Map<u64, u64> = std.Map.new<u64, u64>();
    let seed: u64 = 912;
    for i: u64 in 0..n {{
        let key: u64 = (lcg_raw(mut seed) >> 32) % {width};
        m.insert(key, i + 1)
    }};
    let h: u64 = m.len();
    for k: u64 in 0..{width} {{
        let hit: u64 = try {{ m.get(k)? }} catch {{ _ => 0 }};
        h = fold(h, hit)
    }};
    h
}}"""
    for source, output, body, old_size in (
        (rows, target, mori, "4194304"),
        (suite, suite, blood, "N_STD_MAP_INSERT_U64"),
    ):
        name = body.split("fn ", 1)[1].split("(", 1)[0]
        call = f"{name}({old_size})"
        text = source.read_text()
        head = body.splitlines()[0]
        if text.count(head) != 1 or text.count(call) != 1:
            raise ValueError(f"expected one {name} definition and call in {source}")
        start = text.index(head)
        end = text.index("\n}", start) + 2
        text = text[:start] + body + text[end:]
        output.write_text(text.replace(call, f"{name}(5000000)"))

    # Compute the independent reference with a flat list, outside the timed region.
    last = [0] * width
    seed, mask = 912, (1 << 64) - 1
    for i in range(1, 5000001):
        seed = (6364136223846793005 * seed + 1442695040888963407) & mask
        last[(seed >> 32) % width] = i
    h = sum(v != 0 for v in last)
    for value in last:
        h = ((h ^ value) * 0x100000001b3) & mask
    set_checksum(suite, "map_insert_u64", h)


def join_lengths(rows, suite, target):
    """Keep str_join's joins and length fold, omitting the per-byte fold in both copies."""
    for source, output, loop in (
        (rows, target, """    for b in joined.to_list() {
      h = fold(h, UInt64.from(b.to_int()))
    }
"""),
        (suite, suite, """        for bi: u64 in 0..joined.len {
            h = fold(h, joined.byte(bi).to_u64())
        }
"""),
    ):
        text = source.read_text()
        if text.count(loop) != 1:
            raise ValueError(f"expected one str_join byte loop in {source}")
        output.write_text(text.replace(loop, ""))

    # Compute the new checksum independently. Blood checks a private copy of sums.tsv.
    lengths = [len(f",{k}".join(f"part{i}" for i in range(8))) for k in range(64)]
    h = 0xcbf29ce484222325
    for i in range(200000):
        h = ((h ^ lengths[i & 63] ^ i) * 0x100000001b3) & 0xffffffffffffffff
    set_checksum(suite, "str_join", h)


def build(tmp, source, blood, baseline, control=None, random_width=None):
    # BVR is outside Blood's default workspace. Supply just its manifest and
    # local dependencies. The optional control changes only temporary copies.
    for member in ("bench/bvr", "pkg/tls", "pkg/verify"):
        shutil.copytree(source / member, tmp / member)
    (tmp / "workspace.blood").write_text(
        'Workspace { members: ["bench/bvr", "pkg/tls", "pkg/verify"] }\n'
    )
    (tmp / "bench/bvr/package.blood").write_text(
        'Package {\n    name: "bench.bvr"\n    ffi: Ffi {}\n'
        '    entry: "bench.bvr.suite.main"\n    deps: [Dep { name: "tls", caps: [.Fs] }]\n}\n'
    )
    rows = HERE.parent / "rows.mori"
    if random_width:
        random_writes(rows, tmp / "bench/bvr/suite.blood", tmp / "rows.mori", random_width)
        rows = tmp / "rows.mori"
    elif control == "join_length_control":
        join_lengths(rows, tmp / "bench/bvr/suite.blood", tmp / "rows.mori")
        rows = tmp / "rows.mori"
    elif control:
        permuted = control != "irregular_insert_control"
        changing = control == "changing_insert_control"
        width = 256 if changing or control == "repeated_insert_control" else 4096
        suite = tmp / "bench/bvr/suite.blood"
        for original, copy in ((rows, tmp / "rows.mori"), (suite, suite)):
            if control == "nonlinear_insert_control":
                nonlinear_keys(original, copy)
            elif control == "shuffled_insert_control":
                shuffled_keys(original, copy)
            else:
                irregular_keys(original, copy, permuted, width, changing)
        rows = tmp / "rows.mori"
    for compiler, name in ((MORI, "rows"), (baseline, "baseline")):
        if compiler:
            subprocess.run(
                [compiler, "build", "--release", rows, "-o", tmp / name],
                env={**os.environ, "MORI_CACHE_DIR": str(tmp / (name + "-cache"))}, check=True,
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
        # All programs report the median of five runs inside the process.
        if lang == "Blood":
            cmd = [tmp / "bvr", "--only", name]
        else:
            cmd = [tmp / ("baseline" if lang == "Baseline" else "rows"), name]
        out = subprocess.check_output(cmd, cwd=tmp, env=env, text=True, timeout=120)
        fields = out.split()
        if lang != "Blood" and len(fields) == 3 and fields[:2] == [name, checksum]:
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
    parser.add_argument("--baseline", type=Path, help="also build with this earlier Mori compiler")
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--row", choices=ROWS, action="append", help="select a row (repeatable)")
    selection.add_argument("--join-length", dest="control", action="store_const",
                           const="join_length_control", help="join strings and fold only the lengths")
    selection.add_argument("--irregular-insert", dest="control", action="store_const",
                           const="irregular_insert_control", help="insert quadratic keys in order")
    selection.add_argument("--permuted-insert", dest="control", action="store_const",
                           const="permuted_insert_control", help="insert the same keys out of order")
    selection.add_argument("--repeated-insert", dest="control", action="store_const",
                           const="repeated_insert_control", help="write 256 permuted keys 16 times")
    selection.add_argument("--changing-insert", dest="control", action="store_const",
                           const="changing_insert_control", help="change key order on each of 16 passes")
    selection.add_argument("--nonlinear-insert", dest="control", action="store_const",
                           const="nonlinear_insert_control", help="vary the step within each pass")
    selection.add_argument("--shuffled-insert", dest="control", action="store_const",
                           const="shuffled_insert_control", help="shuffle each of 16 passes over 256 keys")
    selection.add_argument("--random-writes", type=int, choices=(256, 100000),
                           help="make five million writes to this many random integer keys")
    parser.add_argument("--runs", type=int, default=21, help="rounds after one warm-up round")
    parser.add_argument("--samples", type=Path, help="save per-process medians in milliseconds")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    rows = tuple(dict.fromkeys(args.row)) if args.row else ROWS
    if args.control or args.random_writes:
        rows = ("str_join",) if args.control == "join_length_control" else ("map_insert_u64",)
    binary = shutil.which(args.blood)
    if not binary:
        parser.error(f"cannot find Blood executable {args.blood!r}")
    blood = Path(binary).absolute()
    versions = {
        "Mori": subprocess.check_output([MORI, "version"], text=True).strip(),
        "Blood": subprocess.check_output([blood, "--version"], text=True).strip(),
    }
    if args.baseline:
        args.baseline = args.baseline.resolve()
        versions["Baseline"] = subprocess.check_output([args.baseline, "version"], text=True).strip()
    for label, version in versions.items():
        print(label, version, flush=True)
    rng = random.Random(912)
    results = {}
    checksums = {}
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        build(tmp, args.source, blood, args.baseline, args.control, args.random_writes)
        sums = (tmp / "bench/bvr/sums.tsv").read_text().splitlines()
        expected = dict(line.split("\t") for line in sums if line and not line.startswith("#"))
        if not set(rows).issubset(expected):
            parser.error("missing rows in bench/bvr/sums.tsv")
        columns = " ".join(f"{label:>9}" for label in versions)
        print(f"{'Median in-process time (ms)':<32} {columns} {'M/B':>9}")
        for name in rows:
            trial = trial_for(tmp, name, expected[name])
            samples = collect(versions, args.runs, rng, trial)
            label = f"random_{args.random_writes}" if args.random_writes else args.control or name
            results[label] = samples
            checksums[label] = expected[name]
            times = {k: median(v) for k, v in samples.items()}
            columns = " ".join(f"{time:9.3f}" for time in times.values())
            print(f"{label:<32} {columns} {times['Mori']/times['Blood']:9.3f}", flush=True)
    if args.samples:
        report = {
            "versions": versions, "checksums": checksums,
            "medians_of_five_ms": results,
        }
        args.samples.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
