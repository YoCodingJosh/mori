// The grammar against the compiler: `npm test` needs Mori built, with `dune build`.

import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { difference, mistake, trees } from "./tree.mjs";

const here = fileURLToPath(new URL("..", import.meta.url));
const root = join(here, "../..");
const mori = process.env.MORI ?? join(root, "_build/default/bin/main.exe");
const scratch = mkdtempSync(join(tmpdir(), "tree-sitter-mori-"));
after(() => rmSync(scratch, { recursive: true }));

const read = (path) => readFileSync(join(root, path), "utf8");
const files = (...patterns) =>
  execFileSync("git", ["ls-files", ...patterns], { cwd: root, encoding: "utf8" }).trim().split("\n");

/** Compares the two trees of each program the compiler can parse, and gives how many there were. */
function compare(paths) {
  const roots = trees(paths, here);
  let compared = 0;
  paths.forEach((path, i) => {
    const { status, stdout } = spawnSync(mori, ["parse", path], { encoding: "latin1", maxBuffer: 1 << 28 });
    if (status !== 0) return;
    compared++;
    const wrong = mistake(roots[i]) ?? difference(roots[i], stdout);
    assert.equal(wrong, null, `${path}, ${wrong}\n${readFileSync(path, "utf8").slice(0, 2000)}`);
  });
  return compared;
}

/** The programs that are not files of their own, written to files. */
function write(name, programs) {
  return programs.map((program, i) => {
    const path = join(scratch, `${name}-${i}.mori`);
    writeFileSync(path, program);
    return path;
  });
}

test("every program in the repository has the compiler's tree", () => {
  const paths = files("*.mori").map((path) => join(root, path));
  const layout = join(here, "test/programs/layout.mori");
  const all = [...new Set([...paths, layout])];
  assert.equal(compare(all), all.length);
});

test("so does every program in the documents and the tests", () => {
  const documents = files("*.md").flatMap((path) =>
    [...read(path).matchAll(/```mori\n(.*?)```/gs)].map(([, program]) => program),
  );
  // A cram test writes its programs with `cat > name.mori <<'MORI'`.
  const tests = files("test/cram/*.t").flatMap((path) =>
    [...read(path).matchAll(/<<.*\n((?:  > .*\n)+)/g)].map(([, lines]) =>
      lines
        .split("\n")
        .slice(0, -2)
        .map((line) => line.slice(4) + "\n")
        .join(""),
    ),
  );
  assert.ok(compare(write("document", documents)) > 100);
  assert.ok(compare(write("test", tests)) > 300);
});

test("the keywords are the lexer's", () => {
  const table = read("lib/syntax/token.ml").match(/let keyword_text = function\n([\s\S]*?)\n\n/)[1];
  const keywords = [...table.matchAll(/-> "(\w+)"/g)].map(([, word]) => word);
  const { reserved } = JSON.parse(readFileSync(join(here, "src/grammar.json"), "utf8"));
  const reservedHere = reserved.global.map((word) => word.value).filter((word) => word !== "_");
  assert.deepEqual(reservedHere.toSorted(), keywords.toSorted());
});

test("the parser is the one `npm run generate` makes", () => {
  execFileSync("tree-sitter", ["generate", "--output", scratch, join(here, "grammar.js")], { stdio: "pipe" });
  for (const file of ["parser.c", "grammar.json", "node-types.json"])
    assert.ok(
      readFileSync(join(scratch, file)).equals(readFileSync(join(here, "src", file))),
      `src/${file} is out of date: run \`npm run generate\``,
    );
});

/** The names in the tree that start above `line`, by where they are. */
function names(node, line, found = []) {
  if (/^(type_)?identifier$/.test(node.type) && node.span[0] < line) found.push(`${node.span} ${node.text}`);
  for (const child of node.children) if (child.type) names(child, line, found);
  return found;
}

test("a program being typed keeps the names above the cursor", () => {
  const program = read("examples/chat-room.mori").split("\n");
  const cut = program.map((_, i) => [...program.slice(0, i + 1), "let x = foo("].join("\n"));
  const [whole, ...typed] = trees([join(root, "examples/chat-room.mori"), ...write("typed", cut)], here);
  typed.forEach((tree, i) => assert.deepEqual(names(tree, i + 1), names(whole, i + 1)));
});
