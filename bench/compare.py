"""Check the CPU benchmarks, or time them with the legacy word list."""

import argparse
import subprocess
import sys
import tempfile
import time
from pathlib import Path

BENCH = Path(__file__).resolve().parent
MORI = BENCH.parent / "_build/default/bin/main.exe"


def programs(name, out):
    source = BENCH / f"{name}.mori"
    native = out / name
    c = out / f"{name}-c"
    go = out / f"{name}-go"
    subprocess.run([MORI, "build", source, "-o", native], check=True)
    subprocess.run(["cc", "-O2", "-o", c, BENCH / "c" / f"{name}.c"], check=True)
    subprocess.run(["go", "build", "-o", go, BENCH / "go" / name / "main.go"], check=True)
    return {
        "mori run": [MORI, "run", source],
        "Python": [sys.executable, BENCH / "python" / f"{name}.py"],
        "Ruby": ["ruby", BENCH / "ruby" / f"{name}.rb"],
        "mori build": [native],
        "C": [c],
        "Go": [go],
    }


def cases(words):
    if not words:
        yield "fibonacci", ["20"], "10945"
        yield "loops", ["40", "1", "100"], "1750"
        sample = ["kitten", "sitting", "saturday", "sunday"]
        yield "levenshtein", sample, "times: 12\nmin_distance: 3"
        yield "levenshtein", ["a", "a"], "times: 2\nmin_distance: 0"
        return

    yield "fibonacci", ["37"], "39088168"
    for outer, inner in [(100, 100_000), (1_000, 10_000), (10_000, 1_000)]:
        # Each element gets the same sum and an offset in [0, outer).
        base = sum(j % 40 for j in range(inner))
        yield "loops", ["40", str(outer), str(inner)], range(base, base + outer)
    yield "levenshtein", words[:60], "times: 3540\nmin_distance: 7"
    yield "levenshtein", words, "times: 7656\nmin_distance: 7"


def measure(command, args, expected, runs):
    best = float("inf")
    for _ in range(runs):
        start = time.perf_counter()
        output = subprocess.check_output(command + args, text=True).strip()
        best = min(best, time.perf_counter() - start)
        if isinstance(expected, range):
            valid = output.isdecimal() and int(output) in expected
        else:
            valid = output == expected
        if not valid:
            program = " ".join(map(str, command))
            sys.exit(f"{program}: expected {expected!r}, got {output!r}")
    return best


def print_row(label, values):
    print(f"{label:<24}", *(f"{value:>10}" for value in values), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", nargs="?", type=Path, help="upstream levenshtein/input.txt")
    args = parser.parse_args()
    words = args.input.read_text().split() if args.input else []
    if args.input and len(words) != 88:
        parser.error("expected the 88 words of the legacy input.txt")
    if not MORI.is_file():
        parser.error("build Mori first with dune build --profile release")

    with tempfile.TemporaryDirectory() as tmp:
        names = ("fibonacci", "loops", "levenshtein")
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
        if not words:
            print("All CPU benchmark checks passed.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
