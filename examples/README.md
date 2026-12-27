# The Mori corpus

The bootstrap compiler checks all 37 programs: the 26 in the [plan](../PLAN.md),
firefly-jar, a game M19 added, and ten that D0169 added for the standard library. The
[corpus tests](../test/cram/run-corpus.t) run all but firefly-jar,
zlib-crc through a library `mori run` compiles for its C calls (D0122), and the
[game test](../test/cram/game.t) plays firefly-jar. The
[native corpus tests](../test/cram/build-corpus.t) build and run the 25 single-process
executables and compare both tiers with the expected output. The
[coverage guide](../docs/coverage.md) maps each language feature to the programs that use
it.

From the repository root, try a script with its sample input or run a library's tests.

```sh
dune exec mori -- run examples/grep-lite.mori < examples/grep-lite.in
dune exec mori -- test examples/list-props.mori
```

## Conventions

- `NAME.mori` is the program. Its opening comment says what it does and which features it
  exercises. A script may start with a `#!` line before that comment.
- `NAME.out` is its exact expected output.
- `NAME.in`, when present, is fed to the program as standard input.
- `NAME.args`, when present, holds the program's command-line arguments, one per line.
- A program with no `main` and no script statements is a library. The corpus runner checks
  it with `mori test`, and its `.out` is the test report (D0039).
- `lib/` holds modules that programs import (D0037). The runner does not run them.
- A program runs in an empty temporary directory, so any files it writes start fresh on
  every run, and with no environment variables set (D0050).
- A `// requires:` comment on the first line marks a program that needs a later phase.
  The compiler checks it, and the corpus runner skips execution. No program has one now.
- A program that calls C, as zlib-crc does, runs in both tiers. `mori run` compiles a
  library for its C calls, which needs a C compiler and the C library's shared build
  (D0122).
- firefly-jar opens a window with raylib, so it needs raylib and a display. `dune runtest`
  leaves it out; `dune build @test/cram/game` plays it under `xvfb-run`, as CI does.
  The round lasts about ten seconds at 60 frames a second. To watch it, run it on a desktop:
  `dune exec mori -- run examples/firefly-jar.mori < examples/firefly-jar.in`.
- Programs use only features in the [design](../docs/design.md), read as the
  [decision records](../docs/decisions.md) settle it. Library functions they call are
  listed in the [coverage guide](../docs/coverage.md), so the prelude knows what to provide.
