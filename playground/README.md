# The website and playground

[mori-lang.org](https://mori-lang.org): a front page whose race runs, and a playground, both
with Mori in the browser as WebAssembly (D0142).

## Building and testing

A plain `dune build` leaves the WebAssembly out. Building it needs js_of_ocaml and
wasm_of_ocaml 6.5.0, and [Binaryen](https://github.com/WebAssembly/binaryen/releases) 119 or
later on the `PATH`:

```sh
opam install js_of_ocaml.6.5.0 wasm_of_ocaml-compiler.6.5.0
node playground/site.mjs
node --test "playground/test/*.test.mjs"
```

`site.mjs` puts the site in `_build/site`. The tests run in Chrome, which `CHROME` can name, and need Node 22 or later but no packages.
wasm_of_ocaml warns that the socket primitives are missing. They are never called, since a
program there has no network.

## Deploying

`cloudflare.config.ts` describes the site to Cloudflare's CLI, which serves `_build/site` as
static files. After `npm ci` and `npx cf auth login`:

```sh
npm run build && npm test && npm run deploy
```

## Files

- `api/` answers requests, with no JavaScript in it, so `dune runtest` tests it too.
- `main.ml` makes it a function for `worker.js`.
- `worker.js` runs it off the page's thread; `client.js` is the page's side, which stops
  programs.
- `web/` is the site's pages. `site.mjs` fills in their code from `web/samples/` and the corpus,
  and their errors from the compiler, so what they show is what Mori does.
- `web/fonts/` holds subsets of open fonts, each with its license.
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
