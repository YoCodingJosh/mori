// The tour's programs, from src/samples/tour/. The site's build runs each, so what the page says it
// prints is what it prints, and a program that stops working stops the build.

import { spawnSync } from "node:child_process";
import { resolve } from "node:path";
import json from "../generated/std.json";
import type { Mode } from "./mori.ts";
import { encode } from "./share.ts";

const sources = import.meta.glob<string>("../samples/tour/*.mori", {
  query: "?raw",
  import: "default",
  eager: true,
});

/** A program's text, what running it shows, and a link that opens it in the playground. */
export async function step(name: string, mode: Mode) {
  const source = sources[`../samples/tour/${name}.mori`];
  if (source === undefined) throw new Error(`The tour has no program ${name}.mori`);
  const file = `${name}.mori`;
  // A crash's report goes to standard error, and belongs where it came among the rest.
  const { stdout, status, error } = spawnSync("sh", ["-c", '"$0" "$@" 2>&1', resolve("../_build/default/bin/main.exe"), mode, file], {
    cwd: resolve("src/samples/tour"),
    encoding: "utf8",
  });
  if (error) throw error;
  if (status !== 0) throw new Error(`${file} should run, but:\n${stdout}`);
  const link = "/play" + (await encode({ version: json.version, file, source, mode }));
  return { source: source.trimEnd(), output: stdout.trimEnd(), link };
}
