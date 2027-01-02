# The website and playground

[mori-lang.org](https://mori-lang.org) includes a runnable race, a
[tour of Mori’s design](https://mori-lang.org/about), a
[getting started guide](https://mori-lang.org/docs), a
[tour of the language](https://mori-lang.org/docs/tour),
[benchmarks](https://mori-lang.org/docs/benchmarks), the
[standard library's reference](https://mori-lang.org/docs/std) and a
[playground](https://mori-lang.org/play). Mori runs in the browser as WebAssembly (D0142).

On the homepage, **Run 100 schedules** tests a counter until an update is lost or all runs pass.
Each tree represents one schedule. Select **Why did it fall?** on the fallen tree to choose
the order of Ada’s and Grace’s messages in an interactive example. This leaves the real test
and its failing seed intact. **Copy link to this run** shares that test and seed. Open the link
and press **Test** in the playground to replay the failure. **Fix the race** runs all 100
schedules with the new handler.

Three more examples follow the forest. Crash the chat room and join it again to see what
survives a restart. Send requests to the rate limiter and advance its clock by a second or
an hour. **Open in playground** carries the whole sequence over as standard input. In the
diagnostics example, apply or undo Mori’s suggested edit and open either version in the
playground.

The header’s sun and moon switch between light and dark mode across the site, including
the editor. Mori follows the device theme until you pick one. Use the pause button above
the trees to stop the scenery, including the ripples under the bridge. This leaves the race
controls working. The site remembers both preferences in the browser when storage is
available and respects the device’s reduced motion setting.

Each set of commands under **Build Mori from source** has its own **Copy** button. If the
browser blocks clipboard access, the page selects the commands for you to copy.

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
- `src/samples/` holds the short programs on the front page. At build time, `src/lib/demos.ts`
  runs the chat room test and the rate limiter in `../examples/`, checks the typo in
  `src/samples/parse.mori` and runs the corrected program. The controls use these results
  without starting another WebAssembly worker.
- `src/samples/tour/` is the language tour's programs, which `src/lib/tour.ts` runs when the site is built,
  so the output on the page is Mori's.
- `src/pages/docs/benchmarks.astro` reads its figures from a results file in `../bench/`. A test checks
  that `../docs/benchmarks.md` has the same ones.
- `src/styles/site.css` names the site's colors, type and spaces for Tailwind.
- `src/lib/appearance.js` sets the theme and motion before the page is drawn. `Page.astro`
  includes this script and its hash in the page’s content security policy.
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
