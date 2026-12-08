# The Mori corpus

These programs show what Mori feels like before a compiler exists. `PLAN.md` lists all 26,
and `docs/coverage.md` maps each design feature to the programs that use it.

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
- A program that needs a later phase starts with `// requires: phase2`,
  `// requires: phase3` or `// requires: phase4`, and the corpus runner skips it.
- Programs use only features in `docs/design.md`, read as `docs/decisions.md` settles it.
  Library functions they call are listed in `docs/coverage.md`, so the M7 prelude knows
  what to provide.
