# Mori

Mori (森) is a statically typed, actor-based language. Its data is ML-style
values, every stateful object is an isolated actor, and all IO goes through
capabilities that code must be handed. This repo holds the bootstrap compiler
and interpreter, written in OCaml 5.

Nothing compiles Mori yet. The work runs in milestones, listed in
[`PLAN.md`](PLAN.md); the language itself is in [`docs/design.md`](docs/design.md).

## A small example

This script defines a sum type, matches on it, and keeps a running total in an actor.
`tally.add(shape)` reads like a method call, but it sends a message to the `Tally` process
and waits for the reply.

```mori
type Shape =
  | Circle(radius: Float)
  | Rect(width: Float, height: Float)

fn area(shape: Shape) -> Float {
  match shape {
    Circle(r)  -> PI * r ** 2
    Rect(w, h) -> w * h
  }
}

/// Keeps a running total. Only this actor can touch its state.
actor Tally {
  state total: Float = 0.0

  on add(shape: Shape) -> Float {
    total += area(shape)
    total
  }
}

let tally = spawn Tally()
for shape in [Circle(1.0), Rect(2.0, height: 3.0)] {
  print("running total: #{tally.add(shape).to_fixed(2)}")
}
```

It will print:

```
running total: 3.14
running total: 9.14
```

## Influences

Mori's one-line goal is to write it like Ruby, type it like OCaml, run it like C, and have
it fail the way Erlang does. OCaml gives it type inference, algebraic data types and
exhaustive `match`. Erlang and Elixir give it lightweight processes, supervisors and the
pipe operator, and Smalltalk's message-passing objects become those processes. Pony pairs
actors with capabilities, Rust supplies `Result`, `?` and errors that carry fixes, and
Koka's Perceus reference counting replaces a tracing garbage collector. The
[design doc](docs/design.md#what-mori-takes-from-each-language) lists every influence and
what Mori leaves behind from each.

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
