// The pages that `mori doc` writes, in Chrome, opened as files: no server and no network (D0158).

import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, before, test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { launch, open } from "../../playground/test/chrome.mjs";

const mori = fileURLToPath(new URL("../../_build/default/bin/main.exe", import.meta.url));
const dir = mkdtempSync(join(tmpdir(), "mori-doc-"));
const visit = (page, viewport) => open(chrome, pathToFileURL(join(dir, page)).href, viewport);
let chrome;

before(async () => {
  execFileSync(mori, ["doc", "--std", "-o", dir]);
  chrome = await launch();
});

after(async () => {
  await chrome?.close();
  rmSync(dir, { recursive: true });
});

const search = (text) => `(() => {
  const input = document.querySelector("input");
  input.value = ${JSON.stringify(text)};
  input.dispatchEvent(new Event("input"));
  return [...document.querySelectorAll("#results li a")].map((a) => a.textContent);
})()`;

test("every link leads to an entry, and no id is used twice", async () => {
  const pages = ["index.html", ...readdirSync(join(dir, "modules")).map((name) => "modules/" + name)];
  const found = await Promise.all(
    pages.map(async (page) => {
      const evaluate = await visit(page);
      return evaluate(`({
        page: location.pathname,
        ids: [...document.querySelectorAll("[id]")].map((e) => e.id),
        links: [...document.querySelectorAll("a[href]")].map((a) => a.href),
        names: mori_names.map((row) => new URL(document.documentElement.dataset.up + row[3], location).href),
      })`);
    }),
  );
  const ids = new Map(found.map(({ page, ids }) => [page, new Set(ids)]));
  for (const page of found) assert.equal(new Set(page.ids).size, page.ids.length, page.page);
  const links = found.flatMap((page) => [...page.links, ...page.names]);
  assert.ok(links.length > 1000);
  for (const link of new Set(links)) {
    const { protocol, pathname, hash } = new URL(link);
    assert.equal(protocol, "file:", link);
    assert.ok(ids.has(pathname), link);
    if (hash) assert.ok(ids.get(pathname).has(decodeURIComponent(hash.slice(1))), link);
  }
});

test("search finds a name from any page and goes to it", async () => {
  const evaluate = await visit("modules/std.fs.html");
  const [first, ...rest] = await evaluate(search("starts_with"));
  assert.equal(first, "String.starts_with");
  assert.deepEqual(rest, []);
  assert.equal(await evaluate(`document.querySelector("#page").hidden`), true);
  await evaluate(`document.querySelector("form").requestSubmit()`);
  const arrived = `location.hash === "#String.starts_with" && document.readyState === "complete"`;
  while (!(await evaluate(arrived).catch(() => false))) await new Promise((r) => setTimeout(r, 20));
  assert.equal(await evaluate(`document.querySelector(":target b").textContent`), "starts_with");
});

test("search says when there is nothing, and clearing it brings the page back", async () => {
  const evaluate = await visit("index.html");
  assert.deepEqual(await evaluate(search("<b>nothing")), []);
  assert.equal(await evaluate(`document.querySelector("#results").textContent`), "No name has “<b>nothing” in it.");
  assert.equal(await evaluate(`document.querySelector("#results b")`), null);
  await evaluate(search(""));
  assert.equal(await evaluate(`document.querySelector("#page").hidden`), false);
});

test("a name on the same page is reached from the search", async () => {
  const evaluate = await visit("modules/std.json.html");
  await evaluate(search("from_value"));
  await evaluate(`document.querySelector("#results a").click()`);
  assert.equal(await evaluate(`document.querySelector("#page").hidden`), false);
  assert.equal(await evaluate(`location.hash`), "#from_value");
});

test("no page is wider than a phone", async () => {
  for (const page of ["index.html", "modules/std.http.html", "modules/std.prelude.html"]) {
    const evaluate = await visit(page, { width: 360, height: 700 });
    const over = "document.documentElement.scrollWidth - document.documentElement.clientWidth";
    assert.equal(await evaluate(over), 0, page);
  }
});
