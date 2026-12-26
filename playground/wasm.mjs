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

const generated = root + "playground/src/generated/";
mkdirSync(generated, { recursive: true });
writeFileSync(
  generated + "std.json",
  execFileSync(root + "_build/default/bin/main.exe", ["doc", "--std", "--json"], { maxBuffer: 2 ** 26 }),
);
