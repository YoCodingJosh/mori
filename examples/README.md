# The Mori corpus

These programs show what Mori feels like before a compiler exists. `PLAN.md` lists all 25,
and `docs/coverage.md` maps each design feature to the programs that use it.

## Conventions

- `NAME.mori` is the program. Its opening comment says what it does and which features it
  exercises. A script may start with a `#!` line before that comment.
- `NAME.out` is its exact expected output.
- `NAME.in`, when present, is fed to the program as standard input.
- `NAME.args`, when present, holds the program's command-line arguments, one per line.
- A program runs in an empty temporary directory, so any files it writes start fresh on
  every run.
- A program that needs a later phase starts with `// requires: phase2` or
  `// requires: phase4`, and the corpus runner skips it.
- Programs use only features in `docs/design.md`, read as `docs/decisions.md` settles it.
  Library functions they call are listed in `docs/coverage.md`, so the M7 prelude knows
  what to provide.
