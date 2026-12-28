// Builds what the site needs from Mori: its WebAssembly, in public/mori/, where the site serves it
// from, and the standard library's reference, in src/generated/std.json (docs/reference-json.md).

import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("..", import.meta.url));
const built = root + "_build/default/playground/main.bc.wasm";
const served = root + "playground/public/mori/";

execFileSync("dune", ["build", ".", "@playground"], {
  cwd: root,
  env: { ...process.env, MORI_PLAYGROUND: "yes" },
  stdio: "inherit",
});

rmSync(served, { recursive: true, force: true });
cpSync(built + ".js", served + "main.bc.wasm.js");
cpSync(built + ".assets", served + "main.bc.wasm.assets", {
  recursive: true,
  filter: (path) => !path.endsWith(".map"),
});

// Ship the actual license texts with the browser build. The site links to each from /licenses.
// Astro and its Svelte renderer share one license, as do js_of_ocaml and wasm_of_ocaml.
// Zarith's opam package omits its license, so use the same copy as the CLI archives.
const docs = execFileSync("opam", ["var", "doc"], { cwd: root, encoding: "utf8" }).trim();
const npm = root + "playground/node_modules/";
const licenses = {
  mori: root + "LICENSE",
  astro: npm + "astro/LICENSE",
  svelte: npm + "svelte/LICENSE.md",
  tailwindcss: npm + "tailwindcss/LICENSE",
  ocaml: docs + "/ocaml/LICENSE",
  js_of_ocaml: docs + "/js_of_ocaml/LICENSE",
  yojson: docs + "/yojson/LICENSE.md",
  zarith: root + "tools/release/zarith-LICENSE",
};
for (const [name, file] of Object.entries(licenses)) {
  cpSync(file, served + "licenses/" + name + ".txt");
}

const generated = root + "playground/src/generated/";
mkdirSync(generated, { recursive: true });
writeFileSync(
  generated + "std.json",
  execFileSync(root + "_build/default/bin/main.exe", ["doc", "--std", "--json"], { maxBuffer: 2 ** 26 }),
);
