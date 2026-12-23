// Builds Mori's WebAssembly, and puts it where the site serves it from: public/mori/.

import { execFileSync } from "node:child_process";
import { cpSync, rmSync } from "node:fs";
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
