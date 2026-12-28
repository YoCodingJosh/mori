# The website and playground

[mori-lang.org](https://mori-lang.org) includes a runnable race, a
[tour of Mori’s design](https://mori-lang.org/about), a
[getting started guide](https://mori-lang.org/docs), a
[tour of the language](https://mori-lang.org/docs/tour), the
[standard library's reference](https://mori-lang.org/docs/std) and a
[playground](https://mori-lang.org/play). Mori runs in the browser as WebAssembly (D0142).

Switching examples keeps drafts in the current tab until you reset them or reload the page.
**Copy link** shares the current editor contents. **Copy link to this run** shares the code,
inputs and seed that produced the failure, even after you edit the program.

The editor completes names as you type (**Ctrl+Space** asks for them), and explains the code
under the pointer, or at the cursor with **Ctrl+I**.

## Building and testing

The site is [Astro](https://astro.build), in TypeScript, with [Svelte](https://svelte.dev) for
the parts that move and [Tailwind](https://tailwindcss.com) for their looks (D0143). It needs
Node 22.18 or later.

A plain `dune build` leaves the WebAssembly out. Building it needs js_of_ocaml and
wasm_of_ocaml 6.5.0, and [Binaryen](https://github.com/WebAssembly/binaryen/releases) 119 or
later on the `PATH`:

```sh
opam install js_of_ocaml.6.5.0 wasm_of_ocaml-compiler.6.5.0
npm ci
npm run build   # the WebAssembly, the type checks, then the site, into dist/
npm test        # the built site, in Chrome, which `CHROME` can name
```

To work on the pages, run `npm run wasm` once and then `npm run dev`. It is not served with
`public/_headers`, so `npm test` is what tries the site's security policy.

wasm_of_ocaml warns that the socket primitives are missing. They are never called, since a
program there has no network. `package.json` overrides one version, without which
`astro check` cannot load its own compiler.

## Deploying

`cloudflare.config.ts` describes the site to Cloudflare's CLI, which serves `dist/` as static
files. After `npx cf auth login`:

```sh
npm run build && npm test && npm run deploy
```

## Files

- `api/` answers requests, with no JavaScript in it, so `dune runtest` tests it too.
- `main.ml` makes it a function for the worker.
- `wasm.mjs` builds that into `public/mori/`, copies the license texts and generates the reference.
  When a dependency starts shipping in the browser, update the copies and [licenses page](src/pages/licenses.astro)
  together. The browser uses JavaScript’s BigInt for Zarith’s primitives, so it ships no GMP.
- `src/lib/worker.ts` runs it off the page's thread; `mori.ts` is the page's side, which stops
  programs.
- `src/lib/session.svelte.ts` is what the playground holds and does, and `src/components/` shows
  it. `src/pages/` has the pages.
- `src/lib/reference.ts` reads the standard library's reference, which `wasm.mjs` has `mori doc` write
  as [JSON](../docs/reference-json.md), for the pages under `/docs/std` (D0158). Each example's
  link holds a script that prints what it gives.
- `src/lib/place.ts` finds where the editor's text is on the screen, for what it shows beside it.
- `src/samples/` is the front page's programs. Their colors and errors are made when the site is
  built, the errors by the compiler, so what the page shows is what Mori does.
- `src/samples/tour/` is the language tour's programs, which `src/lib/tour.ts` runs when the site is built,
  so the output on the page is Mori's.
- `src/styles/site.css` names the site's colors, type and spaces for Tailwind.
- `public/` is served as it is. `public/fonts/` holds subsets of open fonts, each with its
  license, and `public/_headers` what Cloudflare sends with each file.
- `bigint/` and `system/` are the C primitives that WebAssembly lacks.

## Requests

`new Mori().ask(request, { onOutput, timeout })` takes these fields:

| Field | Meaning |
| --- | --- |
| `op` | `format`, `check`, `run`, `test`, `complete`, `hover`, or a view of the compiler: `core`, `nir` or `c` |
| `source` | the program |
| `file` | its name, `main.mori` by default, which a `module` header must match |
| `args`, `input` | its arguments, a list, and its standard input |
| `seed` | for `run` and `test`, makes each `simulate` run once, with this seed (D0083) |
| `modules` | the files an `import` can read, as an object from path to text |
| `offset` | for `complete` and `hover`, the place in `source` that they are about, in bytes |

and gives an object with some of these:

| Field | Meaning |
| --- | --- |
| `diagnostics` | as `mori check --json` gives them ([the schema](../docs/diagnostics.md)) |
| `report` | the same, as `mori check` prints them |
| `text` | what `format` or a view made, absent when there were errors |
| `exit` | the program's exit code, absent when it did not run |
| `idleTests` | the number of tests when `run` finds neither statements nor a `main` function |
| `items` | for `complete`, what could be written from `start` to `offset`: each has a `text`, a `detail` and `docs`, and `calls` when it is a method whose only call is `()` |
| `code`, `docs` | for `hover`, what to show about the text from `start` to `end`, absent when there is nothing |
| `stopped` | `user`, `timeout` or `limit` (1 MB of output), when it was stopped |
| `error`, `failed` | what went wrong when Mori itself did |

A program's output goes to `onOutput(stream, text)` as it is written.
