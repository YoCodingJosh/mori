// Builds the playground's WebAssembly and puts the site together in _build/site:
//   node playground/site.mjs

import { execFileSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { highlight } from "./web/highlight.js";

const root = fileURLToPath(new URL("..", import.meta.url));
const built = root + "_build/default/";
const site = root + "_build/site/";
const web = root + "playground/web/";
const read = (path) => readFileSync(path, "utf8");

execFileSync("dune", ["build", ".", "@playground"], {
  cwd: root,
  env: { ...process.env, MORI_PLAYGROUND: "yes" },
  stdio: "inherit",
});

rmSync(site, { recursive: true, force: true });
mkdirSync(site, { recursive: true });
cpSync(web, site, { recursive: true, filter: (path) => !path.includes("/web/samples") });
for (const file of ["client.js", "worker.js"]) cpSync(root + "playground/" + file, site + file);
cpSync(built + "playground/main.bc.wasm.js", site + "main.bc.wasm.js");
cpSync(built + "playground/main.bc.wasm.assets", site + "main.bc.wasm.assets", {
  recursive: true,
  filter: (path) => !path.endsWith(".map"),
});

// The playground's programs: the front page's, then the corpus's that need neither the network
// nor C. One without a title is not in the list to pick from.
const programs = {
  counter: ["web", "Counter race", "test"],
  "counter-fixed": ["web", "Counter race, fixed", "test"],
  tally: ["web", "Actors: a running tally", "run"],
  parse: ["web", "A misspelled regex group", "run"],
  notes: ["web", "Capabilities: files", "run"],
  hello: ["corpus", "Hello", "run"],
  shapes: ["corpus", "Shapes", "run"],
  calc: ["corpus", "Calculator", "run"],
  "grep-lite": ["corpus", "Search with a regex", "run"],
  "json-pretty": ["corpus", "JSON printer", "run"],
  "markdown-lite": ["corpus", "Markdown", "run"],
  "frame-parser": ["corpus", "Binary frames", "run"],
  "game-of-life": ["corpus", "Game of life", "run"],
  "string-ext": ["corpus", "Extending String", "run"],
  "list-props": ["corpus", "Property tests", "test"],
  "todo-cli": ["corpus", "To-do list, with files", "run"],
  inventory: ["corpus", "Inventory, with derives", "run"],
  "rate-limiter": ["corpus", "Rate limiter", "run"],
  "kv-store": ["corpus", "Key-value store that crashes", "run"],
  "job-queue": ["corpus", "Job queue", "run"],
  "traffic-light": ["corpus", "Traffic light, with a typed hole", "run"],
  "chat-room": ["corpus", "Chat room, simulated", "test"],
  "plugin-sandbox": ["corpus", "Plugins with Mori.eval", "run"],
};
const examples = {};
for (const [name, [from, title, mode]] of Object.entries(programs)) {
  const base = from === "web" ? web + "samples/" : root + "examples/";
  const file = (extension) =>
    existsSync(`${base}${name}.${extension}`) ? read(`${base}${name}.${extension}`) : "";
  const args = file("args").split("\n").slice(0, -1);
  examples[name] = { title, file: `${name}.mori`, source: file("mori"), args, input: file("in"), mode };
}
examples.inflect = { source: read(root + "examples/lib/inflect.mori") };
writeFileSync(site + "examples.json", JSON.stringify(examples));

// The front page's code comes from files Mori checks, and its errors from Mori.
const report = (name) => {
  const command = [built + "bin/main.exe", ["check", `${name}.mori`]];
  try {
    execFileSync(...command, { cwd: web + "samples", encoding: "utf8", stdio: "pipe" });
  } catch (error) {
    return error.stderr.trimEnd();
  }
  throw new Error(`${name}.mori should not check`);
};
const escape = (text) => text.replace(/&/g, "&amp;").replace(/</g, "&lt;");
const page = read(web + "index.html")
  .replace(/<!-- mori:([\w-]+) -->/g, (_, name) => highlight(examples[name].source.trimEnd()))
  .replace(/<!-- report:([\w-]+) -->/g, (_, name) => escape(report(name)));
writeFileSync(site + "index.html", page);
console.log(`${readdirSync(site).length} entries in ${site}`);
