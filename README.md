# <picture><source media="(prefers-color-scheme: dark)" srcset="playground/public/logo-light.svg"><img src="playground/public/logo.svg" alt="Mori" height="56"></picture>

Mori (森, "forest") is a statically typed, actor-based language that compiles to
native binaries. The goal is to write it like Ruby, type-check it like OCaml, run it
like C, and let it crash like Erlang.

- **Data is immutable values.** Types are algebraic, `match` is exhaustive, and types
  inside a function are inferred.
- **Anything with state is an actor**, a lightweight process with typed messages. When
  one crashes, its supervisor can restart it.
- **Authority is passed in.** A function reaches the disk, network, clock or randomness
  only through a capability it was given. A script's own code finds them in `env`.

After `let snapshot = items`, changing the list in `items` leaves `snapshot`
alone. After `let other = tally`, both names send messages to the same actor.

Try it in the [playground](https://mori-lang.org/play), which runs Mori in your browser.

Mori is early and experimental. The language still changes. `mori new` makes a project, and
`mori add` adds a package from a folder or a git repository. There is no registry yet. A language server, `mori lsp`, works with [VS Code and
Neovim](editors/vscode/README.md). The [milestone plan](PLAN.md) tracks what is done and what
comes next.

## Values and actors

This script defines a sum type, matches on it, and keeps a running total in an actor.
Save it as `tally.mori` and run `dune exec mori -- run tally.mori`.

```mori
type Shape =
  | Circle(radius: Float)
  | Rect(width: Float, height: Float)

fn area(shape: Shape) -> Float {
  match shape {
    Circle(r)  -> pi * r ** 2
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

```text
running total: 3.14
running total: 9.14
```

`tally.add(shape)` sends a message. Because `add` returns a `Float`, the caller waits
for the reply. It waits for a handler that returns nothing too. To continue immediately, write
`send tally.add(shape)`; a script can end before the actor handles what it sends that way.

Use `try tally.add(shape)` to handle a failed call as a `Result`. A call times out after
five seconds. Its handler can still finish, so a retry could count the same shape twice.

## Build and run

The bootstrap compiler is written in OCaml 5 and runs programs two ways:

- `mori run` interprets a program, with its actors on one thread. `mori test` runs its
  tests the same way.
- `mori build` compiles it to a native binary through C, with reference counting instead
  of a garbage collector. Its actors share a thread per core, or as many as
  `MORI_THREADS` says.

On macOS with Homebrew, install GMP and pkg-config for Zarith with
`brew install gmp pkgconf`. For faster startup, macOS release builds of the
CLI link `libgmp.a` when available in Zarith's library directory. Set
`MORI_STATIC_GMP=0` when building to keep Zarith's default linking.
This setting has no effect on binaries produced by `mori build`. The tests also need `timeout`,
from `brew install coreutils`.

With [opam](https://opam.ocaml.org/) 2.2 or newer initialized, run these commands from the repository
root to create a local switch and install the [locked dependencies](mori.opam.locked).

```sh
opam switch create . ocaml-base-compiler.5.5.2 --no-install
opam install . --deps-only --with-test --with-dev-setup --locked
eval "$(opam env)"
dune build
```

Try a script, a pool of worker actors and a simulated chat room.

```sh
dune exec mori -- run examples/hello.mori
dune exec mori -- run examples/job-queue.mori < examples/job-queue.in
dune exec mori -- test examples/chat-room.mori
```

Use `run` for a script or a program with `main`. Use `test` for files like
[chat-room.mori](examples/chat-room.mori) that define tests without a script to run.
The [examples guide](examples/README.md) explains the inputs and expected outputs.

`build` uses the system's C compiler, `$CC` or `cc`. It handles nearly everything `run`
does, including actors, supervisors and HTTP. The exceptions are `simulate` and `Mori.eval`,
which need the interpreter. [E0108](docs/errors/E0108.md) points to the first use of an
unsupported feature. Add `--release` for a smaller binary to ship, or `--cpu=native` to
build for your own processor.

```sh
dune exec mori -- build bench/tak.mori -o tak
./tak 30 20 10
dune exec mori -- build examples/frame-parser.mori -o frame-parser
./frame-parser < examples/frame-parser.in
dune exec mori -- build --release examples/url-shortener.mori -o url-shortener
./url-shortener demo
```

For now, std/http speaks plain HTTP without TLS, and its servers listen only on this
machine's loopback address.

## Calling C

Programs can call C libraries, pass structs by value, and hand C a callback or a buffer to
fill. `mori bindgen` writes the declarations from a header. [zlib-crc](examples/zlib-crc.mori)
is a small example, and [firefly-jar](examples/firefly-jar.mori) is a game drawn with raylib.
C calls work in both `run` and `build`.

## Simulating concurrent tests

Each chat room test runs under 200 schedules. A simulation advances its clock when
all processes are waiting. A failing simulation prints its seed and the command that
replays that schedule, such as:

```sh
dune exec mori -- test --seed 1234567890abcdef examples/chat-room.mori
```

`mori test` makes the same runs each time. To look for a race that they miss, give it some
time to try new schedules once the tests have passed. It stops at the first failure:

```sh
dune exec mori -- test --explore 10m examples/chat-room.mori
```

In a test, `sim.settle()` waits for the other processes to become idle. A crashed
worker is idle too, so settling alone does not fail the test. Use `link(spawn Worker())`
when a worker crash should also fail the test, and a monitor or `try` when the crash is
the behavior under test.

## Exploring Mori

- [grep-lite](examples/grep-lite.mori) turns named regex captures into typed fields.
- [rate-limiter](examples/rate-limiter.mori) uses a manual clock to control time.
- [plugin-sandbox](examples/plugin-sandbox.mori) runs scripts with `Mori.eval`, explicit
  capabilities and resource budgets.
- [url-shortener](examples/url-shortener.mori) is the design's web service. Run it with
  `demo` to play a client against its own server, or without to serve on port 8080.
- The [design](docs/design.md), [grammar](docs/grammar.md) and [decision records](docs/decisions.md)
  explain the language. See the [benchmarks](docs/benchmarks.md) for how Mori compares with other languages.

## Working on the compiler

```sh
dune runtest
dune build @fmt
dune exec mori -- fmt --check examples/ stdlib/ bench/
dune exec mori -- check examples/*.mori examples/lib/*.mori
```

`dune fmt` formats OCaml sources. `mori fmt` formats Mori sources.
The `todo` in [traffic-light.mori](examples/traffic-light.mori) is intentional.
It shows how the checker reports the expected type and suggests values in scope.

## Influences

OCaml supplies type inference, algebraic data types and exhaustive `match`.
Mori combines Swift's value semantics with Smalltalk's message-passing objects.
Each object is a process with a mailbox, links and supervision in the Erlang
tradition. Elixir contributes the pipe operator, Ruby the trailing blocks,
Pony the pairing of actors and capabilities, and Rust `Result` and `?`.

The native compiler models [Nir](lib/native/nir.ml) on Lean's λRC and uses
[Perceus reference counting](lib/native/rc.ml) from Koka. The
[design doc](docs/design.md#what-mori-takes-from-each-language) covers the
other influences and the trade-offs behind them.

## License

Copyright © 2026 Josh Kennedy

Mori is licensed under the [Apache License 2.0](LICENSE).

`mori build` links the [Mori runtime](runtime/) into your native binary. When
you distribute that binary, include a copy of [LICENSE](LICENSE) for the runtime.
You can choose a separate license for your own code.
