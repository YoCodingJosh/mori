"""Check the CPU, Float and messaging benchmarks, or time them with the legacy word list."""

import argparse
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

BENCH = Path(__file__).resolve().parent
MORI = BENCH.parent / "_build/default/bin/main.exe"


def build(name, out):
    """Builds the Mori and Go versions of a benchmark, returning their paths."""
    native = out / name
    go = out / f"{name}-go"
    subprocess.run([MORI, "build", BENCH / f"{name}.mori", "-o", native], check=True)
    subprocess.run(["go", "build", "-o", go, BENCH / "go" / name / "main.go"], check=True)
    return native, go


def programs(name, out):
    """Each column's command and the environment it adds, for a CPU benchmark."""
    return {
        "mori run": ([MORI, "run", BENCH / f"{name}.mori"], {}),
        "Python": ([sys.executable, BENCH / "python" / f"{name}.py"], {}),
        "Ruby": (["ruby", BENCH / "ruby" / f"{name}.rb"], {}),
        **compiled(name, out),
    }


def compiled(name, out):
    """The columns that are binaries, which are all that the Float benchmarks have."""
    native, go = build(name, out)
    c = out / f"{name}-c"
    # Match Mori's rounding after each product on CPUs with fused multiply-add (D0123).
    flags = ["-ffp-contract=off"] if name in ("mandelbrot", "nbody") else []
    subprocess.run(["cc", "-O2", *flags, "-o", c, BENCH / "c" / f"{name}.c", "-lm"], check=True)
    return {"mori build": ([native], {}), "C": ([c], {}), "Go": ([go], {})}


def messaging(out):
    """The ring's columns: built Mori and Go each on one thread, then on every core."""
    native, go = build("ring", out)
    return {
        "mori run": ([MORI, "run", BENCH / "ring.mori"], {}),
        "built, 1": ([native], {"MORI_THREADS": "1"}),
        "built, all": ([native], {}),
        "Go, 1": ([go], {"GOMAXPROCS": "1"}),
        "Go, all": ([go], {}),
    }


def cases(words):
    if not words:
        yield "tak", ["18", "12", "6"], "7"
        yield "trees", ["3", "4"], "93"
        yield "fibonacci", ["20"], "10945"
        yield "loops", ["40", "1", "100"], "1750"
        sample = ["kitten", "sitting", "saturday", "sunday"]
        yield "levenshtein", sample, "times: 12\nmin_distance: 3"
        yield "levenshtein", ["a", "a"], "times: 2\nmin_distance: 0"
        return

    # Ordinary calls, then allocation.
    yield "tak", ["30", "20", "10"], "11"
    yield "trees", ["40", "17"], "10485720"
    yield "fibonacci", ["37"], "39088168"
    for outer, inner in [(100, 100_000), (1_000, 10_000), (10_000, 1_000)]:
        # Each element gets the same sum and an offset in [0, outer).
        base = sum(j % 40 for j in range(inner))
        yield "loops", ["40", str(outer), str(inner)], range(base, base + outer)
    yield "levenshtein", words[:60], "times: 3540\nmin_distance: 7"
    yield "levenshtein", words, "times: 7656\nmin_distance: 7"


def float_cases(timed):
    if not timed:
        yield "mandelbrot", "20", "33118"
        yield "nbody", "10", "0.000061 1.500161 3.000252 4.500324 6.000313"
        yield "matmul", "4", "63.0"
        return
    yield "mandelbrot", "400", "13162060"
    yield "nbody", "1000000", "-2678.039848 76.974928 -893.807694 629.594611 629.426926"
    yield "matmul", "400", "81670113.0"


def ring_cases(timed):
    """Actors, tokens and hops: one token's latency, then many tokens' throughput."""
    sizes = [(1_000, 1, 1_000_000), (1_000, 100, 10_000), (100_000, 1_000, 1_000)]
    for actors, tokens, hops in sizes if timed else [(10, 3, 20), (3, 10, 20)]:
        expected = f"{tokens} tokens made {tokens * hops} hops around {actors} actors"
        yield [str(actors), str(tokens), str(hops)], expected


def measure(program, args, expected, runs):
    command, extra = program
    env = {**os.environ, **extra}
    best = float("inf")
    for _ in range(runs):
        start = time.perf_counter()
        output = subprocess.check_output(command + args, text=True, env=env).strip()
        best = min(best, time.perf_counter() - start)
        if isinstance(expected, range):
            valid = output.isdecimal() and int(output) in expected
        else:
            valid = output == expected
        if not valid:
            shown = " ".join(map(str, command))
            sys.exit(f"{shown}: expected {expected!r}, got {output!r}")
    return best


def print_row(label, values):
    print(f"{label:<24}", *(f"{value:>10}" for value in values), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", nargs="?", type=Path, help="upstream levenshtein/input.txt")
    blood = parser.add_mutually_exclusive_group()
    blood.add_argument(
        "--blood", action="store_const", const="blood", help="include the paired Mori/Blood suite"
    )
    blood.add_argument(
        "--blood-bin", dest="blood", metavar="PATH", help="include Blood using this executable"
    )
    args = parser.parse_args()
    words = args.input.read_text().split() if args.input else []
    if args.input and len(words) != 88:
        parser.error("expected the 88 words of the legacy input.txt")
    if not MORI.is_file():
        parser.error("build Mori first with dune build --profile release")

    if args.blood:
        command = [sys.executable, BENCH / "blood" / "compare.py", "--blood", args.blood]
        if not words:
            command.append("--check")
        result = subprocess.run(command)
        if result.returncode:
            sys.exit(result.returncode)

    with tempfile.TemporaryDirectory() as tmp:
        names = ("tak", "trees", "fibonacci", "loops", "levenshtein")
        commands = {name: programs(name, Path(tmp)) for name in names}
        if words:
            print_row("Benchmark (s)", commands["fibonacci"])
        for name, inputs, expected in cases(words):
            results = [
                measure(command, inputs, expected, 3 if words else 1)
                for command in commands[name].values()
            ]
            if words:
                label = f"{len(inputs)} words" if name == "levenshtein" else " ".join(inputs)
                print_row(f"{name} {label}", (f"{t:.4f}" for t in results))
        floats = {
            name: compiled(name, Path(tmp)) for name in ("mandelbrot", "nbody", "matmul")
        }
        if words:
            print()
            print_row("Floats (s)", floats["nbody"])
        for name, size, expected in float_cases(bool(words)):
            results = [
                measure(command, [size], expected, 3 if words else 1)
                for command in floats[name].values()
            ]
            if words:
                print_row(f"{name} {size}", (f"{t:.4f}" for t in results))
        ring = messaging(Path(tmp))
        if words:
            print()
            print_row("Messaging (s)", ring)
        for inputs, expected in ring_cases(bool(words)):
            results = [
                measure(program, inputs, expected, 3 if words else 1) for program in ring.values()
            ]
            if words:
                print_row(f"ring {' '.join(inputs)}", (f"{t:.4f}" for t in results))
        if not words:
            print("All benchmark checks passed.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
