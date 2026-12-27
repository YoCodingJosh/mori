// What the packed extension holds, which .vscodeignore lists by hand.

import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("..", import.meta.url));

test("the package holds every file its manifest names", () => {
  const { languages, grammars } = JSON.parse(readFileSync(root + "package.json", "utf8")).contributes;
  const named = languages
    .flatMap(({ configuration, icon }) => [configuration, icon.light, icon.dark])
    .concat(grammars.map(({ path }) => path));
  const packed = execFileSync(process.execPath, ["node_modules/@vscode/vsce/vsce", "ls", "--no-dependencies"], {
    cwd: root,
    encoding: "utf8",
  }).split("\n");
  for (const path of named) assert.ok(packed.includes(path.replace("./", "")), path);
});
