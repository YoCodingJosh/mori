# Mori

Mori (森) is a statically typed, actor-based language. This repo holds its
bootstrap compiler and interpreter, written in OCaml 5.

## Read first

- `docs/design.md` — the language design; the spec until `docs/grammar.md` covers a feature
- `docs/grammar.md` — the source of truth for syntax
- `docs/decisions.md` — numbered decision records
- `PLAN.md` — milestones and gates; work on the current milestone only

## Commands

- Build: `dune build`
- Test everything: `dune runtest`
- Accept new golden output: `dune promote` (review the diff first)
- Format OCaml: `dune fmt`
- Run the compiler: `dune exec mori -- check examples/hello.mori`

## Rules

- Work milestone by milestone. A milestone is done only when its gate passes in CI.
  Stop at each gate and summarize what was built, what was deferred, and anything
  that touched the design.
- Never add a language feature that is not in `docs/design.md`. If the corpus or the
  implementation needs a language change, write a record in `docs/decisions.md` and
  flag it in your summary. Never diverge silently.
- Locked decisions in `PLAN.md` change only with Josh's approval.
- User errors are diagnostics, never exceptions. Each new error gets a code in
  `lib/diag/codes.ml`, a page in `docs/errors/`, and a cram test.
- Every diagnostic has a precise span. Add a fix whenever the right edit is clear.
- Compiler bugs raise `Ice` (internal compiler error) naming the broken invariant.
  Never `failwith` on user input.
- Matches over AST, type and Core variants are exhaustive: no `_` arms there, no
  `Obj.magic`, and no global mutable state outside explicit context records.
- Stages depend one way: syntax, resolve, types, core, then interp and native, which
  never import each other. `fmt` and `bindgen` depend only on `syntax`. A stage never imports a later
  one.
- One commit per task, with its tests. `dune runtest` passes before every commit.
- Write for readers, human and agent: short modules, named helpers, comments that
  say why rather than what.

## Native code

OCaml first. The runtime that `mori build` links into every binary is C in `runtime/`
(D0093); C++ or Rust may join it when a need arises, with a decision record saying what
needs them. For the compiler itself, put C, C++ or Rust in `native/` only for stdlib
performance or FFI, and only with a decision record.
