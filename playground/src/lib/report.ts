// The front page's errors come from Mori, when the site is built.

import { spawnSync } from "node:child_process";
import { resolve } from "node:path";

/** What `mori check` prints for a sample that has an error. */
export function report(name: string) {
  const mori = resolve("../_build/default/bin/main.exe");
  const { stderr, error } = spawnSync(mori, ["check", `${name}.mori`], {
    cwd: resolve("src/samples"),
    encoding: "utf8",
  });
  if (error) throw error;
  if (!stderr.startsWith("error")) throw new Error(`${name}.mori should have an error`);
  return stderr.trimEnd();
}
