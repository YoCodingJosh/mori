"""Compare release programs, CLI startup and one-line edits with a local Blood toolchain."""

import argparse
import json
import os
import random
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from statistics import median

HERE = Path(__file__).resolve().parent
MORI = HERE.parents[1] / "_build/default/bin/main.exe"


def events(path, rows, *, reverse=False):
    """ASCII so byte and scalar lengths agree. Include JSON escapes and varied IDs."""
    count = total = 0
    with path.open("w", encoding="ascii", newline="\n") as out:
        for i in range(rows):
            name = f"tool-{i % 97}"
            note = "x" * (i % 64) + '\n"'
            active = i % 3 != 0
            record = dict(id=i, name=name, active=active, note=note)
            if reverse:
                record = dict(reversed(record.items()))
            print(json.dumps(record, separators=(",", ":")), file=out)
            if active:
                count += 1
                total += i + len(name) + len(note)
    return f"{count} {total}"


def fibonacci_case(n):
    # Both recursive programs sum F(i) for i below n. Check that sum iteratively.
    a, b, total = 0, 1, 0
    for _ in range(n):
        total += a
        a, b = b, a + b
    return "fibonacci", str(n), 1, str(total)


def mandelbrot_cases(size, check):
    # Escape totals from bench/c/mandelbrot.c with -ffp-contract=off (D0123).
    totals = {
        1: 2, 7: 4533, 20: 33118, 33: 90434,
        400: 13_162_060, 800: 52_651_229, 1201: 118_655_270,
    }
    expected = str(totals[size])
    yield "mandelbrot", str(size), 1, expected
    lanes = min(3, size) if check else 8
    for threads in (1, 2 if check else 8):
        yield "parallel", f"{lanes} grid {size}", threads, expected


def map_cases(check):
    if check:
        yield "drain", "0", 1, "0"
        yield "drain", "257", 1, "33153"
        yield "churn", "1000 17", 1, "517653"
        return

    for n in (5000, 10000, 20000, 100_000, 200_000, 400_000, 1_000_000):
        yield "drain", str(n), 1, str(n * (n + 1) // 2)
    n, width = 1_000_000, 4096
    yield "churn", f"{n} {width}", 1, str((n + width) * (n + width + 1) // 2)


def drain_cases(check):
    # Empty input measures startup. Fresh maps in one process amortize it.
    for n in ((0, 257) if check else (0, 5000, 10000, 20000, 100_000)):
        yield "drain", str(n), 1, str(n * (n + 1) // 2)
    # One million removals per timed process. Include the smallest full-suite
    # drain without charging for a fresh process on each map.
    repeats = [(257, 3, 1), (257, 3, 3)] if check else [
        (10000, 100, 1), (10000, 100, 3), (5000, 200, 1),
    ]
    for n, reps, stride in repeats:
        # Weight by position so swapping two removed values changes the checksum.
        expected = reps * sum((i + 1) * (i * stride + 1) for i in range(n))
        yield "repeat-drain", f"{n} {reps} {stride}", 1, str(expected)


def hex_cases(check, tmp, fixtures):
    if check:
        yield "bulk", "hex 17 3 2", 1, "204"
        sizes = [(31, 3), (257, 2)]
    else:
        yield "bulk", "hex 256 256 4000", 1, str(2 * 65536 * 4000)
        sizes = [(32, 400_000), (65536, 4000)]
    # Both programs decode Python's lowercase reference once and compare every output.
    for size, reps in sizes:
        path = tmp / f"hex-{size}.txt"
        path.write_text(bytes(i % 256 for i in range(size)).hex(), encoding="ascii")
        inputs = f"{size} {reps}"
        fixtures["hex", inputs] = path
        yield "hex", inputs, 1, str(reps)


def encode_cases(check, tmp, fixtures):
    if check:
        yield "bulk", "encode 17 3 2", 1, "112"
    else:
        yield "bulk", "encode 256 256 3000", 1, str((65536 + 256 + 2) * 3000)

    # Match the bulk input, then exercise multibyte text and more frequent escapes.
    for kind, text, reps in [
        ("short", 'tool "Mori" reading C:\\logs\\app\n', 400_000),
        ("ascii", ("x" * 255 + "\n") * (1 if check else 256), 3000),
        ("mixed", ("森é😀" * 6 + ' Mori "\\\n\t') * (1 if check else 1024), 3000),
    ]:
        path = tmp / f"encode-{kind}.json"
        path.write_text(json.dumps(text, ensure_ascii=False), encoding="utf-8")
        count = str(3 if check else reps)
        inputs = f"{kind} {count}"
        fixtures["encode", inputs] = path
        yield "encode", inputs, 1, count


def cases(check):
    # Name, arguments, thread setting, expected stdout.
    if check:
        yield fibonacci_case(20)
        yield from mandelbrot_cases(20, check)
        yield "bulk", "split 17 3 2", 1, "8"
        return

    yield fibonacci_case(37)
    yield from mandelbrot_cases(800, check)
    yield "bulk", "split 256 256 5000", 1, str(257 * 5000)


def package(path):
    path.mkdir()
    (path / "package.blood").write_text(
        'Package {\n    name: "kernels"\n    version: "0.1.0"\n    entry: "kernels.main"\n}\n'
    )


def build(blood, tmp, name):
    source = HERE / f"{name}.mori"
    if not source.exists():
        source = HERE.parent / source.name
    native = {"Mori": tmp / f"{name}-mori", "Blood": tmp / f"{name}-blood"}
    subprocess.run(
        [MORI, "build", "--release", source, "-o", native["Mori"]],
        env={**os.environ, "MORI_CACHE_DIR": str(tmp / "cache")},
        check=True,
    )
    project = tmp / name
    package(project)
    shutil.copyfile(HERE / f"{name}.blood", project / "main.blood")
    subprocess.run(
        [blood, "build", "--release", "-o", native["Blood"]], cwd=project, check=True,
    )
    return native


def timed(cmd, **kwargs):
    start = time.perf_counter_ns()
    stdout = subprocess.check_output(cmd, timeout=120, **kwargs)
    return (time.perf_counter_ns() - start) / 1e6, stdout


def collect(languages, runs, rng, trial):
    """Shuffle the programs within each round and discard the first round."""
    samples = {lang: [] for lang in languages}
    if not runs:
        # Exercise both the first invocation and a subsequent edit or cache hit.
        for lang in samples:
            trial(lang, 0)
            trial(lang, 1)
        return
    for i in range(runs + 1):
        order = list(samples)
        rng.shuffle(order)
        for lang in order:
            elapsed = trial(lang, i)
            if i > 0:
                samples[lang].append(elapsed)
    return samples


def measure(label, runs, rng, trial):
    samples = collect(("Mori", "Blood"), runs, rng, trial)
    if not runs:
        return
    m, b = map(median, samples.values())
    print(f"{label:<32} {m:9.2f} {b:9.2f} {m/b:9.2f}", flush=True)
    return samples


def run_programs(programs, args, threads, expected, data):
    env = {**os.environ, "MORI_THREADS": str(threads), "BLOOD_THREADS": str(threads)}

    def trial(lang, _):
        cmd = [programs[lang], *args.split()]
        with data.open("rb") as stdin:
            elapsed, output = timed(cmd, env=env, stdin=stdin)
        if output != (expected + "\n").encode():
            raise ValueError(f"{cmd}: expected {expected!r}, got {output!r}")
        return elapsed

    return trial


def edits(blood, path, count, *, test=False, unchanged=False):
    """Time one CLI invocation. Write any changed input before starting the clock."""
    package(path)
    files = {"Mori": path / "main.mori", "Blood": path / "main.blood"}
    options = ["test"] if test else ["check", "--json"]
    commands = {"Mori": [MORI, *options, "main.mori"], "Blood": [blood, *options]}
    sources = {}
    for lang, param, ty in (("Mori", "_ x", "Int"), ("Blood", "x", "i64")):
        header = "" if lang == "Mori" else "namespace kernels\n\n"
        functions = []
        for j in range(count):
            value = "VALUE" if j == count - 1 else j
            functions.append(f"fn calc{j}({param}: {ty}) -> {ty} {{\n  x + {value}\n}}")
        sources[lang] = header + "\n\n".join(functions) + "\n"
        if test:
            sources[lang] += '\ntest "increases" {\n  assert calc0(41) > 41\n}\n'

    def trial(lang, i):
        if i == 0 or not unchanged:
            files[lang].write_text(sources[lang].replace("VALUE", str(10000 + i)))
        elapsed, output = timed(commands[lang], cwd=path)
        if test:
            if lang == "Mori":
                passed = b'test "increases" ... ok' in output and b"1 passed, 0 failed" in output
            else:
                status = b"cached=1" if unchanged and i else b"executed=1"
                passed = b"passed=1" in output and status in output
            if not passed:
                raise ValueError(f"{lang} test: {output!r}")
            return elapsed
        result = json.loads(output)
        if lang == "Mori":
            clean = result == []
        else:
            clean = result["ok"] and not result["diagnostics"] and result["defs"] == count
        if not clean:
            raise ValueError(f"{lang} check: {result}")
        return elapsed

    return trial


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--blood", default="blood", help="Blood executable (default: on PATH)")
    group = parser.add_mutually_exclusive_group()
    for name, workloads in [
        ("startup", "CLI version and unchanged test reruns"),
        ("edit", "CLI checks, tests after editing and unchanged test reruns"),
        ("fibonacci", "recursive Fibonacci at several sizes"),
        ("mandelbrot", "serial and parallel Mandelbrot at several grid sizes"),
        ("maps", "drain and churn"),
        ("drain", "single and repeated ordered map drains"),
        ("events", "typed JSON in both field orders"),
        ("encode", "JSON string length and full output"),
        ("hex", "hex length and full output"),
    ]:
        group.add_argument(f"--{name}", dest="only", action="store_const", const=name,
                           help=f"only compare {workloads}")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="check small inputs without reporting times")
    mode.add_argument("--runs", type=int, default=11, help="timed pairs after one warm-up pair")
    parser.add_argument("--samples", type=Path, help="write raw times in milliseconds as JSON")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    if args.check and args.samples:
        parser.error("--samples requires a timed run")
    runs = 0 if args.check else args.runs
    if not MORI.is_file():
        parser.error("build Mori with dune build --profile release bin/main.exe")
    binary = shutil.which(args.blood)
    if not binary:
        parser.error(f"cannot find Blood executable {args.blood!r}")
    blood = Path(binary).absolute()
    commands = {"Mori": [MORI, "version"], "Blood": [blood, "--version"]}
    versions = {k: subprocess.check_output(v, text=True).strip() for k, v in commands.items()}
    print(*versions.values(), sep="\n", flush=True)
    rng = random.Random(912)
    results = {}
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        suite = [] if args.only else list(cases(args.check))
        fixtures = {}
        if args.only == "fibonacci":
            limits = (0, 1, 2, 3, 20) if args.check else (30, 34, 37, 38)
            suite.extend(fibonacci_case(n) for n in limits)
        if args.only == "mandelbrot":
            for size in ((1, 7, 20, 33) if args.check else (400, 800, 1201)):
                suite.extend(mandelbrot_cases(size, args.check))
        if args.only in (None, "encode"):
            suite.extend(encode_cases(args.check, tmp, fixtures))
        if args.only in (None, "hex"):
            suite.extend(hex_cases(args.check, tmp, fixtures))
        if args.only in (None, "events"):
            for order in ("", "reversed"):
                path = tmp / f"events{order}.ndjson"
                fixtures["events", order] = path
                expected = events(path, 100 if args.check else 100_000, reverse=bool(order))
                suite.append(("events", order, 1, expected))
        if args.only in (None, "maps"):
            suite.extend(map_cases(args.check))
        if args.only == "drain":
            suite.extend(drain_cases(args.check))
        binaries = {name: build(blood, tmp, name) for name in dict.fromkeys(c[0] for c in suite)}
        sizes = {n: {k: p.stat().st_size for k, p in pair.items()} for n, pair in binaries.items()}
        if not args.check:
            print(f"{'Median wall time (ms)':<32} {'Mori':>9} {'Blood':>9} {'M/B':>9}")
        if args.only == "startup":
            def version(lang, _):
                elapsed, output = timed(commands[lang])
                if output.decode().strip() != versions[lang]:
                    raise ValueError(f"{lang} version: {output!r}")
                return elapsed

            results["version"] = measure("version", runs, rng, version)
        for name, inputs, threads, expected in suite:
            label = f"{name} {inputs}".rstrip() + f" ({threads}T)"
            stdin = fixtures.get((name, inputs), Path(os.devnull))
            # JSON fixture labels stay in the report. Pass only the repeat count.
            args_text = inputs.partition(" ")[2] if name in ("events", "encode") else inputs
            trial = run_programs(binaries[name], args_text, threads, expected, stdin)
            results[label] = measure(label, runs, rng, trial)
        if args.only in (None, "edit"):
            for count in (1, 1000):
                label = f"check after edit (n={count})"
                trial = edits(blood, tmp / f"edit{count}", count)
                results[label] = measure(label, runs, rng, trial)
        if args.only in (None, "edit", "startup"):
            for unchanged in ([True] if args.only == "startup" else [False, True]):
                label = "test unchanged" if unchanged else "test after edit"
                trial = edits(blood, tmp / label, 1, test=True, unchanged=unchanged)
                results[label] = measure(label, runs, rng, trial)
    if args.check:
        print("All Mori/Blood checks passed.")
    if args.samples:
        report = {"versions": versions, "binary_bytes": sizes, "samples_ms": results}
        args.samples.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
