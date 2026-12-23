# The playground

Mori in the browser (D0142): the front end, interpreter and native backend as WebAssembly,
run in a worker. The page itself is still to come; [PLAN.md](../PLAN.md#web-playground) says what
it will do.

## Building and testing

A plain `dune build` leaves the playground out. Building it needs js_of_ocaml and
wasm_of_ocaml 6.5.0, and [Binaryen](https://github.com/WebAssembly/binaryen/releases) 119 or
later on the `PATH`:

```sh
opam install js_of_ocaml.6.5.0 wasm_of_ocaml-compiler.6.5.0
MORI_PLAYGROUND=yes dune build . @playground
node --test playground/test/
```

The tests run in Chrome, which `CHROME` can name, and need Node 22 or later but no packages.
wasm_of_ocaml warns that the socket primitives are missing. They are never called, since a
program there has no network.

## Files

- `api/` answers requests, with no JavaScript in it, so `dune runtest` tests it too.
- `main.ml` makes it a function for `worker.js`.
- `worker.js` runs it off the page's thread; `client.js` is the page's side, which stops
  programs.
- `bigint/` and `system/` are the C primitives that WebAssembly lacks.

## Requests

`new Mori().ask(request, { onOutput, timeout })` takes these fields:

| Field | Meaning |
| --- | --- |
| `op` | `format`, `check`, `run`, `test`, or a view of the compiler: `core`, `nir` or `c` |
| `source` | the program |
| `file` | its name, `main.mori` by default, which a `module` header must match |
| `args`, `input` | its arguments, a list, and its standard input |
| `seed` | for `run` and `test`, makes each `simulate` run once, with this seed (D0083) |
| `modules` | the files an `import` can read, as an object from path to text |

and gives an object with some of these:

| Field | Meaning |
| --- | --- |
| `diagnostics` | as `mori check --json` gives them ([the schema](../docs/diagnostics.md)) |
| `report` | the same, as `mori check` prints them |
| `text` | what `format` or a view made, absent when there were errors |
| `exit` | the program's exit code, absent when it did not run |
| `stopped` | `user`, `timeout` or `limit` (1 MB of output), when it was stopped |
| `error`, `failed` | what went wrong when Mori itself did |

A program's output goes to `onOutput(stream, text)` as it is written.
