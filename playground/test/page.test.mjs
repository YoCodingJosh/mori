// The site's pages in a browser, as a reader uses them, with the playground's gate (PLAN.md).

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { after, before, test } from "node:test";
import { fileURLToPath } from "node:url";
import { launch, open, serve } from "./chrome.mjs";
import { decode, encode } from "../src/lib/share.ts";
import { highlight, tokens } from "../src/lib/highlight.ts";

const root = fileURLToPath(new URL("../../", import.meta.url));
const read = (path) => readFileSync(root + path, "utf8");
const { examples } = JSON.parse(read("playground/dist/examples.json"));

let chrome, server;

before(async () => {
  server = await serve(root + "playground/dist");
  chrome = await launch();
});

after(async () => {
  await chrome?.close();
  server?.close();
});

/** Opens a page in a tab of its own, with `$`, and `until` to wait for a condition. */
async function visit(path) {
  const evaluate = await open(chrome, `http://127.0.0.1:${server.address().port}${path}`);
  await evaluate(`
    globalThis.$ = (id) => document.getElementById(id);
    globalThis.until = async (holds) => {
      for (const end = Date.now() + 15000; !holds();) {
        if (Date.now() > end) throw new Error("waited too long for " + holds);
        await new Promise((resolve) => setTimeout(resolve, 20));
      }
    };
    globalThis.ended = () => until(() => /^(Finished|Ended|Stopped|Not run|Compiled)/.test($("status").textContent));
    undefined`);
  if (path.startsWith("/play")) {
    await evaluate(`until(() => "ready" in document.body.dataset)`);
  } else {
    await evaluate(`until(() => !$("run").disabled)`);
  }
  return evaluate;
}

test("the front page's race fails, replays and is fixed", async () => {
  const page = await visit("/");
  const trees = `({ passed: document.querySelectorAll("#forest .passed").length,
    failed: document.querySelectorAll("#forest .failed").length, story: $("story").textContent,
    report: $("report").textContent })`;
  const press = (id) =>
    page(`(async () => { $("${id}").click();
      // The page draws just after the click.
      await new Promise((drawn) => setTimeout(drawn)); await until(() => !$("run").disabled); return ${trees} })()`);
  const raced = await press("run");
  assert.deepEqual([raced.passed, raced.failed], [45, 1]);
  assert.match(raced.story, /^Run 46 failed after 45 passed/);
  const seed = /seed ([0-9a-f]{16})/.exec(raced.report)[1];
  const replayed = await press("replay");
  assert.match(replayed.report, new RegExp(`left: {2}1\\n {2}right: 2\\n {2}in run 1 of 1 \\(seed ${seed}\\)`));
  const fixed = await press("fix");
  assert.deepEqual([fixed.passed, fixed.failed], [100, 0]);
});

test("the gate: a shared link to M9's race replays its failure in a fresh tab", async () => {
  const source = /cat > race\.mori <<'MORI'\n([^]*?)\n  > MORI/
    .exec(read("test/cram/simulate.t"))[1]
    .replaceAll(/^  > ?/gm, "")
    .concat("\n");
  const seed = "b9c770958d86303f";
  const link = await encode({
    version: "0.1.0-dev", file: "race.mori", source, args: ["a", "b"], input: "in\n", mode: "test", seed,
  });
  const page = await visit("/play" + link);
  const restored = await page(`({ file: $("file").value, args: $("args").value, input: $("input").value,
    seed: $("seed-text").textContent, source: document.querySelector("#editor textarea").value })`);
  assert.deepEqual(restored, {
    file: "race.mori", args: "a\nb", input: "in\n", seed: `Replaying seed ${seed}`, source,
  });
  const replayed = await page(`(async () => { $("test").click();
    await until(() => $("status").textContent.startsWith("Ended")); return $("pane").textContent })()`);
  assert.match(replayed, /left: {2}1\n {2}right: 2\n {2}in run 1 of 1 \(seed b9c770958d86303f\)/);
  const all = await page(`(async () => { $("unseed").click();
    await until(() => $("pane").textContent.includes("of 100")); await ended(); return $("pane").textContent })()`);
  assert.match(all, /in run 26 of 100 \(seed b9c770958d86303f\)/);
  // The failing run's own link carries its seed.
  const shared = await page(`(async () => { $("share-run").click();
    await until(() => location.hash.length > 5 && /ink/.test($("status").textContent)); return location.hash })()`);
  assert.equal((await decode(shared)).seed, seed);
});

test("a fix is applied from the problem it belongs to", async () => {
  const page = await visit("/play?example=parse");
  const output = await page(`(async () => {
    const fix = () => [...document.querySelectorAll("#problems button")].find((b) => b.textContent.startsWith("Fix"));
    await until(fix);
    fix().click();
    await until(() => $("problems").children.length === 0);
    $("run").click();
    await until(() => $("status").textContent.startsWith("Finished"));
    return $("pane").textContent;
  })()`);
  assert.equal(output, "ada\n");
});

test("each view shows the compiler's, or why it cannot", async () => {
  const page = await visit("/play?example=hello");
  const view = (name) =>
    page(`(async () => { $("tab-${name}").click();
      await until(() => $("status").textContent === "Compiled"); return $("pane").textContent })()`);
  assert.match(await view("c"), /^\/\* Generated by `mori build` from hello\.mori/);
  const refused = await visit("/play?example=plugin-sandbox");
  const shown = await refused(`(async () => { $("tab-nir").click();
    await until(() => $("pane").textContent !== ""); return $("pane").textContent })()`);
  assert.match(shown, /^error\[E0108\]/);
});

test("stopping an endless loop leaves the editor usable", async () => {
  const link = await encode({ version: "0.1.0-dev", source: "for _ in 0..<9000000000 {\n}\n", mode: "run" });
  const page = await visit("/play" + link);
  const after = await page(`(async () => {
    $("run").click();
    await until(() => !$("stop").hidden);
    $("stop").click();
    await until(() => $("status").textContent === "Stopped");
    const area = document.querySelector("#editor textarea");
    area.focus();
    area.select();
    document.execCommand("insertText", false, 'print("still here")\\n');
    $("run").click();
    await until(() => $("status").textContent.startsWith("Finished"));
    return $("pane").textContent;
  })()`);
  assert.equal(after, "still here\n");
});

test("a damaged link opens an example", async () => {
  const page = await visit("/play#p=notalink");
  assert.equal(await page(`$("file").value`), "counter.mori");
});

test("every example runs to an end", async () => {
  const failing = new Set(["counter", "parse", "traffic-light"]);
  for (const [name, { mode }] of Object.entries(examples)) {
    const page = await visit(`/play?example=${name}`);
    const status = await page(`(async () => { $("${mode}").click(); await ended(); return $("status").textContent })()`);
    if (!failing.has(name)) assert.match(status, /^Finished/, `${name}: ${status}`);
  }
});

test("picking an example opens it, and its link", async () => {
  const page = await visit("/play");
  const opened = await page(`(async () => {
    $("example").value = "todo-cli";
    $("example").dispatchEvent(new Event("change", { bubbles: true }));
    await until(() => $("file").value === "todo-cli.mori");
    return [location.search, document.querySelector("#editor textarea").value];
  })()`);
  assert.deepEqual(opened, ["?example=todo-cli", examples["todo-cli"].source]);
});

test("a run that is replaced says nothing more", async () => {
  const source = "for _ in 0..<9000000000 {\n}\n";
  const page = await visit("/play" + (await encode({ version: "0.1.0-dev", source, mode: "run" })));
  const after = await page(`(async () => {
    $("run").click();
    await until(() => $("status").textContent === "Running");
    $("example").value = "hello";
    $("example").dispatchEvent(new Event("change", { bubbles: true }));
    await until(() => $("file").value === "hello.mori");
    $("run").click();
    await until(() => $("status").textContent.startsWith("Finished"));
    return [$("stop").hidden, $("pane").textContent];
  })()`);
  assert.deepEqual(after, [true, read("examples/hello.out")]);
});

test("links keep what they carry", async () => {
  const state = {
    version: "1", file: "森.mori", source: 'print("森 🌲")\n', args: ["ä"], input: "", mode: "run", seed: "",
  };
  assert.deepEqual(await decode(await encode(state)), state);
});

test("no word runs into a name or a link", async () => {
  const page = await visit("/");
  const joined = await page(`[...document.querySelectorAll("p code, p a")].flatMap((e) => {
    const [before, after] = [e.previousSibling?.textContent ?? "", e.nextSibling?.textContent ?? ""];
    return /\\w$/.test(before) || /^\\w/.test(after) ? [e.parentNode.textContent] : [];
  })`);
  assert.deepEqual(joined, []);
});

test("coloring loses nothing of any program", () => {
  for (const { source } of Object.values(examples)) {
    assert.equal(tokens(source).map(([, piece]) => piece).join(""), source);
  }
  assert.equal(
    highlight('let a = "x#{b}" // c'),
    '<span class="t-keyword">let</span> a = <span class="t-string">"x</span>#{b<span class="t-string">}"</span> <span class="t-comment">// c</span>',
  );
});
