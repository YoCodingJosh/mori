# Mori

Mori (森) is a statically typed, actor-based language. Its data is ML-style
values, every stateful object is an isolated actor, and all IO goes through
capabilities that code must be handed. This repo holds the bootstrap compiler
and interpreter, written in OCaml 5.

Nothing compiles Mori yet. The work runs in milestones, listed in
[`PLAN.md`](PLAN.md); the language itself is in [`docs/design.md`](docs/design.md).

## Build

Create a local opam switch from the lockfile, then build and test with dune:

```sh
opam switch create . --deps-only --with-test --with-dev-setup --locked
dune build
dune runtest
dune exec mori -- --help
```

`dune fmt` formats the OCaml sources, and CI fails if they are not formatted.

## License

Mori is licensed under the [Apache License 2.0](LICENSE).
