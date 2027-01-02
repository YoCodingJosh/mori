// The site's pages in a browser, as a reader uses them, with the playground's gate (PLAN.md).

import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, before, test } from "node:test";
import { fileURLToPath } from "node:url";
import { launch, open, serve } from "./chrome.mjs";
import { decode, encode } from "../src/lib/share.ts";
import { highlight, tokens } from "../src/lib/highlight.ts";
import { binariesAvailable, downloads } from "../src/lib/site.ts";

const root = fileURLToPath(new URL("../../", import.meta.url));
const read = (path) => readFileSync(root + path, "utf8");
const { examples } = JSON.parse(read("playground/dist/examples.json"));
const currentVersion = execFileSync(root + "_build/default/bin/main.exe", ["--version"], { encoding: "utf8" }).trim();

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
async function visit(path, viewport) {
  const evaluate = await open(chrome, `http://127.0.0.1:${server.address().port}${path}`, viewport);
  await evaluate(`
    globalThis.$ = (id) => document.getElementById(id);
    globalThis.edit = (field, value) => {
      field.value = value;
      field.dispatchEvent(new Event("input", { bubbles: true }));
    };
    globalThis.pick = (name) => {
      $("example").value = name;
      $("example").dispatchEvent(new Event("change", { bubbles: true }));
    };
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
  } else if (path === "/") {
    await evaluate(`until(() => !$("run").disabled)`);
  }
  return evaluate;
}

test("the race can be started without scrolling on a phone or laptop", async () => {
  const sizes = [[320, 568], [375, 667], [390, 844], [832, 600], [1024, 600], [1280, 720]];
  for (const [width, height] of sizes) {
    const page = await visit("/", { width, height });
    const bottom = await page('document.fonts.ready.then(() => $("run").getBoundingClientRect().bottom)');
    assert.ok(bottom <= height, `button ends at ${bottom} on ${width}×${height}`);
    assert.ok(await page('$("forest").getBoundingClientRect().top >= $("run").getBoundingClientRect().bottom'));
  }
});

test("the forest follows the device and switching theme keeps the failed run and editor", async () => {
  const page = await visit("/", {
    width: 390, height: 844,
    media: { "prefers-color-scheme": "dark", "prefers-reduced-motion": "reduce" },
  });
  const appearance = `[getComputedStyle(document.documentElement).colorScheme, $("toggle-theme").ariaPressed]`;
  try {
    assert.deepEqual(await page(appearance), ["dark", "true"]);
    assert.equal(await page('$("toggle-motion").checkVisibility()'), false);
    assert.equal(await page('document.getAnimations().length'), 0);
    const { report } = await runRace(page, "run");
    assert.ok(report.includes("seed"));
    await page('$("toggle-theme").click()');
    assert.deepEqual(await page(appearance), ["light", "false"]);
    assert.equal(await page('$("report").textContent'), report);
    const play = await visit("/play", {
      width: 320, height: 640, media: { "prefers-color-scheme": "dark" },
    });
    assert.deepEqual(await play(appearance), ["light", "false"]);
    const source = await play('document.querySelector("#editor textarea").value');
    assert.ok(source.includes("actor Counter"));
    await play('$("toggle-theme").click()');
    assert.equal(await play('document.querySelector("#editor textarea").value'), source);
    assert.deepEqual(await play(appearance), ["dark", "true"]);
    const docs = await visit("/docs/std", {
      width: 960, height: 720, media: { "prefers-color-scheme": "light" },
    });
    assert.deepEqual(await docs(appearance), ["dark", "true"]);
    await page('until(() => $("toggle-theme").ariaPressed === "true")');
  } finally {
    await page('localStorage.removeItem("mori-theme")');
  }
});

test("the scenery can be paused, remembered and resumed independently of the race", async () => {
  const screen = { width: 960, height: 720, media: { "prefers-reduced-motion": "no-preference" } };
  const page = await visit("/", screen);
  const motion = `[...new Set(document.getAnimations().filter((a) =>
    a.effect.target.closest("#forest, .riverside")).map((a) => a.playState))]`;
  try {
    assert.deepEqual(await page(motion), ["running"]);
    await page('$("toggle-motion").click()');
    assert.deepEqual(await page(motion), ["paused"]);
    const again = await visit("/", screen);
    assert.equal(await again('$("toggle-motion").ariaPressed'), "true");
    assert.deepEqual(await again(motion), ["paused"]);
    await again('$("toggle-motion").click()');
    assert.deepEqual(await again(motion), ["running"]);
    await page('until(() => $("toggle-motion").ariaPressed === "false")');
  } finally {
    await page('localStorage.removeItem("mori-motion")');
  }
});

test("mobile navigation and playground actions fit on one row", async () => {
  for (const width of [320, 360, 384, 416, 480, 560]) {
    const page = await visit("/", { width, height: 640 });
    const height = await page('document.fonts.ready.then(() => document.querySelector("header").offsetHeight)');
    assert.ok(height <= 70, `header at ${width}px wraps to ${height}px`);
    assert.equal(await page("document.documentElement.scrollWidth"), width);
  }
  const play = await visit("/play", { width: 320, height: 640 });
  assert.equal(await play('document.fonts.ready.then(() => $("run").offsetTop === $("share").offsetTop)'), true);
  assert.equal(await play("document.documentElement.scrollWidth"), 320);
});

test("the site links to About and runnable docs, with attribution and public preview URLs", async () => {
  for (const path of ["/", "/about", "/docs"]) {
    const page = await visit(path);
    assert.equal(await page(`document.querySelector('header nav a[href="/about"]').textContent.trim()`), "About");
    assert.equal(await page(`document.querySelector('header nav a[href="/docs"]').textContent.trim()`), "Docs");
    const current = await page(`[...document.querySelectorAll('header nav a[aria-current="page"]')]
      .map((a) => a.pathname)`);
    assert.deepEqual(current, path === "/" ? [] : [path], path);
    assert.match(await page('document.querySelector("footer").textContent'), /© 2026 Josh Kennedy/);
    assert.equal(await page('document.querySelector("link[rel=canonical]").href'), "https://mori-lang.org" + path);
    const preview = await page(`document.querySelector('meta[property="og:image"]').content`);
    assert.equal(preview, "https://mori-lang.org/social.png?v=2");
    assert.equal(await page(`document.querySelector('meta[name="twitter:image"]').content`), preview);
    const alt = await page(`document.querySelector('meta[property="og:image:alt"]').content`);
    assert.ok(alt.startsWith("Mori 森. Race conditions have seeds. A statically typed language for concurrent software."));
    assert.equal(await page(`document.querySelector('meta[name="twitter:image:alt"]').content`), alt);
    const names = await page(`[...document.querySelectorAll('main a[href^="/play?"]')].map(
      (a) => new URL(a.href).searchParams.get("example"))`);
    for (const name of names) assert.ok(Object.hasOwn(examples, name), name);
    if (path === "/") {
      const sections = await page(`[...document.querySelectorAll('#programs nav a[href^="#"]')]
        .map((a) => document.querySelector(a.hash)?.id)`);
      assert.deepEqual(sections, ["supervision", "simulated-time", "diagnostics"]);
      for (const name of ["job-queue", "chat-room", "rate-limiter", "parse"]) assert.ok(names.includes(name), name);
      const intro = await page(`[...document.querySelectorAll("main h1 + p a")].map((link) => link.hash)`);
      assert.deepEqual(intro, ["#diagnostics", "#supervision"]);
      const setup = await page(`document.querySelector("main h1 + p + p a").getAttribute("href")`);
      assert.equal(setup, binariesAvailable ? downloads : "#install");
      assert.ok(await page('$("install").textContent.includes("mori -- build examples/job-queue.mori")'));
    }
    if (path === "/about") {
      assert.equal(await page('document.querySelector("main h1").textContent.trim()'), "About Mori");
      assert.ok(names.includes("chat-room") && names.includes("rate-limiter"));
    }
    if (path === "/docs") {
      assert.ok(names.includes("hello") && names.includes("counter"));
      assert.equal(await page(`document.querySelector('main nav a[href="/docs/std"]').textContent`), "Standard library");
    }
  }
});

const modules = readdirSync(root + "playground/dist/docs/std")
  .filter((file) => file.endsWith(".html"))
  .map((file) => "/docs/std/" + file.slice(0, -".html".length));

test("every link in the docs leads somewhere", async () => {
  const pages = await Promise.all(["/docs", "/docs/tour", "/docs/benchmarks", "/docs/std", ...modules].map(async (path) => {
    const page = await visit(path);
    return page(`({ path: ${JSON.stringify(path)}, ids: [...document.querySelectorAll("[id]")].map((e) => e.id),
      links: [...document.querySelectorAll("a[href]")].map((a) => a.href) })`);
  }));
  const ids = new Map(pages.map((page) => [page.path, new Set(page.ids)]));
  for (const page of pages) assert.equal(new Set(page.ids).size, page.ids.length, page.path);
  const names = JSON.parse(read("playground/dist/docs/std/names.json"));
  const here = `http://127.0.0.1:${server.address().port}`;
  const links = [...pages.flatMap((page) => page.links), ...names.map((name) => here + name[3])];
  assert.ok(links.length > 1000);
  for (const link of new Set(links)) {
    const { origin, pathname, hash } = new URL(link);
    if (origin !== here || !pathname.startsWith("/docs")) continue;
    assert.ok(ids.has(pathname), link);
    if (hash) assert.ok(ids.get(pathname).has(decodeURIComponent(hash.slice(1))), link);
  }
});

test("the benchmarks page shows the figures in docs/benchmarks.md", async () => {
  const tables = Object.values(JSON.parse(read("bench/results-2027-01-02.json")));
  const written = read("docs/benchmarks.md").split("\n").filter((line) => line.startsWith("| "));
  const page = await visit("/docs/benchmarks");
  for (const { id, rows } of tables) {
    const shown = await page(`[...$("${id}").querySelectorAll("tbody tr")].map((row) => row.cells.length)`);
    assert.equal(shown.length, rows.length, id);
    for (const { label, times, ratios } of rows) {
      const figures = [...times.map((t) => t.toFixed(2)), ...ratios.map((r) => r.toFixed(2) + "×")].join(" | ");
      assert.ok(written.some((line) => line.startsWith(`| ${label}`) && line.endsWith(`| ${figures} |`)), label);
    }
  }
});

test("a project's own pages link to entries that the reference has", async () => {
  const dir = mkdtempSync(join(tmpdir(), "mori-project-"));
  try {
    execFileSync(root + "_build/default/bin/main.exe", ["new", "grove"], { cwd: dir, stdio: "pipe" });
    writeFileSync(dir + "/grove/src/trees.mori", `module Trees

import std/fs
import std/json

pub fn first(_ trees: Map[String, List[Int]], or other: json.Value) -> Result[Int?, json.Error] {
  Ok(None)
}

pub fn open(_ dir: fs.Dir) -> Float {
  1.0
}
`);
    execFileSync(root + "_build/default/bin/main.exe", ["doc"], { cwd: dir + "/grove", stdio: "pipe" });
    const page = readFileSync(dir + "/grove/doc/modules/trees.html", "utf8");
    const links = [...page.matchAll(/href="https:\/\/mori-lang\.org([^"#]+)#([^"]+)">([^<]+)</g)];
    assert.deepEqual(links.map((link) => link[3]),
      ["Map", "String", "List", "Int", "Value", "Result", "Int", "Error", "Dir", "Float"]);
    for (const [, path, anchor] of links) {
      assert.ok(read(`playground/dist${path}.html`).includes(`id="${decodeURIComponent(anchor)}"`), path + anchor);
    }
  } finally {
    rmSync(dir, { recursive: true });
  }
});

test("the reference's search finds a name in another module", async () => {
  const page = await visit("/docs/std/json");
  const search = (text) => page(`(async () => {
    const input = document.querySelector("search input");
    input.focus();
    edit(input, ${JSON.stringify(text)});
    await until(() => document.querySelector("search [role=status]"));
    return [...document.querySelectorAll("search li a")].map((a) => a.textContent);
  })()`);
  await page(`until(() => !document.querySelector("astro-island[ssr]"))`);
  assert.deepEqual(await search("starts_with"), ["String.starts_with"]);
  assert.equal((await search("get"))[0], "Map.get");
  assert.deepEqual(await search("<i>nothing"), []);
  assert.equal(await page(`document.querySelector("search [role=status]").textContent.trim()`), "No name has “<i>nothing” in it.");
  await search("starts_with");
  await page(`document.querySelector("search input").dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }))`);
  const arrived = `location.pathname + location.hash === "/docs/std/prelude#String.starts_with" && document.readyState === "complete"`;
  while (!(await page(arrived).catch(() => false))) await new Promise((resolve) => setTimeout(resolve, 20));
  assert.equal(await page(`document.querySelector(":target b").textContent`), "starts_with");
});

test("the header stays at the top, and the footer is never above the window's bottom", async () => {
  for (const path of ["/", "/about", "/docs", "/docs/tour", "/docs/benchmarks", "/docs/std", "/docs/std/json", "/licenses", "/404"]) {
    for (const viewport of [{ width: 360, height: 700 }, { width: 1280, height: 720 }, { width: 2560, height: 2400 }]) {
      const page = await visit(path, viewport);
      const seen = await page(`(async () => {
        await document.fonts.ready;
        scrollTo({ top: document.documentElement.scrollHeight, behavior: "instant" });
        await new Promise((resolve) => setTimeout(resolve, 50));
        const box = (name) => document.querySelector("body > " + name).getBoundingClientRect();
        return { top: box("header").top, height: box("header").height, bottom: box("footer").bottom,
          window: innerHeight };
      })()`);
      const where = `${path} ${viewport.width}`;
      assert.equal(seen.top, 0, where);
      assert.ok(seen.height <= 70.5, `${where}: the header is ${seen.height} high`);
      assert.ok(Math.abs(seen.bottom - seen.window) <= 1, `${where}: the footer ends at ${seen.bottom}`);
    }
  }
});

test("a link to a place in a page stops below the header", async () => {
  for (const place of ["/docs#tests", "/docs/benchmarks#method", "/docs/std/prelude#String.starts_with"]) {
    for (const width of [360, 1280]) {
      const page = await visit(place, { width, height: 700 });
      const gap = await page(`(async () => {
        await document.fonts.ready;
        location.hash = "";
        location.hash = ${JSON.stringify(new URL(place, "http://x").hash)};
        await new Promise((resolve) => setTimeout(resolve, 50));
        return document.querySelector(":target").getBoundingClientRect().top
          - document.querySelector("header").getBoundingClientRect().bottom;
      })()`);
      assert.ok(gap >= 0 && gap < 60, `${place} ${width}: ${gap}`);
    }
  }
});

test("About and the docs fit a phone", async () => {
  for (const path of ["/", "/about", "/docs", "/docs/tour", "/docs/benchmarks", "/docs/std", "/docs/std/http", "/docs/std/prelude", "/licenses"]) {
    const page = await visit(path, { width: 360, height: 700 });
    const over = "document.documentElement.scrollWidth - document.documentElement.clientWidth";
    assert.equal(await page(over), 0, path);
  }
});

test("each example in the reference opens in the playground as a program that runs", async () => {
  const links = modules.flatMap((path) =>
    [...read(`playground/dist${path}.html`).matchAll(/href="\/play(#p=[^"]+)"/g)].map((match) => match[1]));
  assert.ok(links.length > 100);
  const page = await visit("/play");
  for (const link of links) {
    const { source, file, mode, version } = await decode(link);
    assert.deepEqual([file, mode, version], ["example.mori", "run", currentVersion]);
    const ask = (op) => page(`(async () => { let printed = "";
      const answer = await mori.ask(${JSON.stringify({ op, source, file })}, { onOutput: (_, text) => { printed += text; } });
      return { ...answer, printed }; })()`);
    const [ran, formatted] = [await ask("run"), await ask("format")];
    assert.equal(formatted.text, source);
    assert.deepEqual(ran.diagnostics ?? [], [], source);
    assert.ok(ran.exit === 0 && ran.printed !== "", source);
  }
});

test("each step of the tour prints in the playground what the page says", async () => {
  const tour = await visit("/docs/tour");
  const steps = await tour(`[...document.querySelectorAll("article section")].flatMap((section) => {
    const [code, output] = section.querySelectorAll("pre");
    return code ? [{ id: section.id, code: code.textContent, output: output.textContent,
      link: section.querySelector('a[href^="/play#"]').hash }] : [];
  })`);
  assert.equal(steps.length, 11);
  const page = await visit("/play");
  for (const { id, code, output, link } of steps) {
    const { source, file, mode } = await decode(link);
    assert.deepEqual([source.trimEnd(), file], [code, `${id}.mori`]);
    const ran = await page(`(async () => { let printed = "";
      const answer = await mori.ask(${JSON.stringify({ op: mode, source, file })}, { onOutput: (_, text) => { printed += text; } });
      return { ...answer, printed }; })()`);
    assert.equal(ran.exit, 0, id);
    assert.equal(ran.printed.trimEnd(), output, id);
  }
});

// Astro loads each demo's controls when it comes into view.
async function demo(id) {
  const page = await visit("/", { width: 320, height: 640 });
  await page(`(async () => {
    document.querySelector('a[href="#${id}"]').click();
    await until(() => !$("${id}").closest("astro-island").hasAttribute("ssr"));
  })()`);
  assert.equal(await page("document.documentElement.scrollWidth"), 320);
  return page;
}

test("a supervised room restarts empty and accepts a new guest through the same reference", async () => {
  const page = await demo("supervision");
  const state = () => page(`[$("room-guests").textContent, $("room-restarts").textContent]`);
  assert.deepEqual(await state(), ["ada", "0"]);
  assert.match(await page('$("room-code").textContent'), /Supervisor.start/);
  await page('$("room-action").click()');
  assert.deepEqual(await state(), ["Empty", "1"]);
  assert.match(await page('$("room-code").textContent'), /room.whisper[^]*assert room.names\(\) == \[\]/);
  await page('$("room-action").click()');
  assert.deepEqual(await state(), ["late", "1"]);
  assert.match(await page('$("room-code").textContent'), /assert room.join\(late,[^]*\* late joined/);
  const room = await page('$("supervision").textContent');
  assert.ok(room.includes('test "a crashed room restarts empty" ... ok (200 runs)'));
  await page('$("room-action").click()');
  assert.deepEqual(await state(), ["ada", "0"]);
});

test("the manual clock spends and refills tokens, and the playground reproduces those requests", async () => {
  const page = await demo("simulated-time");
  // The link is the same element throughout, and leads somewhere new after each press.
  const press = (id) => page(`(async () => {
    const link = $("clock-play");
    const before = link.href;
    $("clock-${id}").click();
    await Promise.resolve();
    const shown = [$("clock-time").textContent, $("clock-tokens").textContent, $("clock-marks")?.textContent ?? ""];
    await until(() => link.href !== before);
    if (!link.isConnected) throw new Error("the playground link was replaced");
    return shown;
  })()`);
  assert.deepEqual(await press("send"), ["00:00:00", "0 of 3 tokens", "+++--"]);
  assert.deepEqual(await press("send"), ["00:00:00", "0 of 3 tokens", "-----"]);
  assert.deepEqual(await press("second"), ["00:00:01", "1 of 3 tokens", ""]);
  assert.deepEqual(await press("send"), ["00:00:01", "0 of 3 tokens", "+----"]);
  assert.deepEqual(await press("hour"), ["01:00:01", "3 of 3 tokens", ""]);
  assert.deepEqual(await press("send"), ["01:00:01", "0 of 3 tokens", "+++--"]);
  const hash = await page('$("clock-play").hash');
  assert.ok(hash.startsWith("#p="));
  const { input, source } = await decode(hash);
  assert.equal(source, examples["rate-limiter"].source);
  assert.equal(input, "try 5\ntry 5\nwait 1s\ntry 5\nwait 1h\ntry 5\n");
  assert.deepEqual(await press("reset"), ["00:00:00", "3 of 3 tokens", ""]);
  assert.equal(await page('$("clock-play").search'), "?example=rate-limiter");
  const play = await visit("/play" + hash);
  const printed = await play(`(async () => { $("run").click(); await ended(); return $("pane").textContent; })()`);
  assert.match(printed, /\[3601s\] try 5: \+\+\+--\n0 of 3 tokens left, 13 refused/);
});

test("the typo demo applies the compiler edit, opens the repaired program and can undo it", async () => {
  const page = await demo("diagnostics");
  const code = () => page('$("diagnostic-source").textContent');
  const original = examples.parse.source.trimEnd();
  assert.equal(await code(), original);
  assert.match(await page('$("diagnostic-result").textContent'), /E0050.*usr.*did you mean.*user/s);
  await page('$("diagnostic-fix").click()');
  const fixed = original.replace("m.usr", "m.user");
  assert.equal(await code(), fixed);
  assert.equal(await page('$("diagnostic-output").textContent'), "ada");
  const hash = await page('$("diagnostic-play").hash');
  assert.equal((await decode(hash)).source.trimEnd(), fixed);
  await page('$("diagnostic-fix").click()');
  assert.equal(await code(), original);
  assert.equal(await page('$("diagnostic-play").search'), "?example=parse");
  const play = await visit("/play" + hash);
  const output = await play(`(async () => { $("run").click(); await ended(); return $("pane").textContent; })()`);
  assert.equal(output.trim(), "ada");
});

async function runRace(page, id) {
  const trees = `({ passed: document.querySelectorAll("#forest .passed").length,
    failed: document.querySelectorAll("#forest .failed").length, story: $("story").textContent,
    report: $("report").textContent })`;
  return page(`(async () => {
    $("${id}").focus({ preventScroll: true });
    $("${id}").click();
    await new Promise((drawn) => setTimeout(drawn));
    await until(() => $("report") && document.querySelector('[aria-labelledby="race-title"] button:enabled'));
    return ${trees};
  })()`);
}

test("the front page's race fails, replays and is fixed", async () => {
  const page = await visit("/", { width: 1280, height: 720 });
  const raced = await runRace(page, "run");
  assert.equal(raced.failed, 1);
  assert.equal(await page("document.activeElement.id"), "fix");
  assert.match(raced.story, new RegExp(`^Run ${raced.passed + 1} failed after ${raced.passed} passed`));
  assert.equal(await page('$("client").checkVisibility()'), true);
  assert.equal(await page('$("source").checkVisibility()'), false);
  assert.equal(await page('$("why").getAttribute("aria-expanded")'), "false");
  await page('$("source").closest("details").querySelector("summary").click()');
  assert.ok(await page('$("source").checkVisibility() && $("report").checkVisibility()'));
  const seed = /seed ([0-9a-f]{16})/.exec(raced.report)[1];
  const replayed = await runRace(page, "replay");
  assert.equal(await page("document.activeElement.id"), "replay");
  assert.deepEqual([replayed.passed, replayed.failed], [raced.passed, 1]);
  assert.match(replayed.report, new RegExp(`left: {2}1\\n {2}right: 2\\n {2}in run 1 of 1 \\(seed ${seed}\\)`));
  assert.equal(await page('$("replay").textContent.trim()'), `Replay run ${raced.passed + 1}`);
  const fixed = await runRace(page, "fix");
  assert.equal(await page("document.activeElement.id"), "original");
  assert.deepEqual([fixed.passed, fixed.failed], [100, 0]);
  assert.ok(await page('!$("why") && !$("share-run") && !$("scheduler")'));
  assert.equal(await page('$("source").textContent'), examples["counter-fixed"].source.trimEnd());
  const changes = await page(`[...document.querySelectorAll("#source mark")].map((line) => line.textContent.trim())`);
  assert.deepEqual(changes, ["on add(_ n: Int) {", "count += n", "counter.add(1)"]);
  assert.ok(await page(`$("original").parentElement.querySelector('a[href="/play?example=job-queue"]') !== null`));
  assert.equal((await runRace(page, "original")).failed, 1);
  assert.equal(await page('$("source").querySelector("mark") === null'), true);
});

test("the fallen tree lets a reader choose the message order without changing the original failure", async () => {
  const page = await visit("/", { width: 320, height: 568 });
  const { report } = await runRace(page, "run");
  const opened = await page(`(async () => {
    $("why").click();
    await until(() => document.activeElement.id === "scheduler-title");
    return [$("why").getAttribute("aria-expanded"), $("count").textContent, document.body.scrollWidth];
  })()`);
  assert.deepEqual(opened, ["true", "0", 320]);
  const play = (order) => page(`(async () => {
    $("start-over").click();
    for (const actor of "${order}") {
      await Promise.resolve();
      $(actor === "a" ? "ada" : "grace").click();
    }
    await until(() => $("ada").disabled && $("grace").disabled && document.activeElement === $("toggle-add"));
    return [$("count").textContent, $("schedule-story").textContent.split(".")[0]];
  })()`);
  const both = ["2", "Both updates counted"];
  const lost = ["1", "One update lost"];
  for (const order of ["aagg", "ggaa"]) assert.deepEqual(await play(order), both, order);
  for (const order of ["agag", "agga", "gaga", "gaag"]) assert.deepEqual(await play(order), lost, order);
  await page('$("toggle-add").click()');
  for (const order of ["ag", "ga"]) assert.deepEqual(await play(order), both, order);
  assert.equal(await page('$("report").textContent'), report);
  assert.equal(await page('$("source").textContent'), examples.counter.source.trimEnd());
  await page('$("why").click()');
  assert.ok(await page('$("race-explanation").hidden && !$("scheduler")'));
  await page('$("why").click()');
  const fixed = await runRace(page, "fix-all");
  assert.deepEqual([fixed.passed, fixed.failed], [100, 0]);
  assert.ok(await page('!$("why") && !$("scheduler")'));
});

test("the homepage shares the failed test and seed, including when the clipboard is unavailable", async () => {
  const page = await visit("/");
  const { report } = await runRace(page, "run");
  const seed = /seed ([0-9a-f]{16})/.exec(report)[1];
  const [link, copied, fallback] = await page(`(async () => {
    await until(() => $("open-run"));
    let copied;
    navigator.clipboard.writeText = async (value) => { copied = value; };
    $("share-run").click();
    await until(() => $("share-run").textContent.includes("Link copied"));
    navigator.clipboard.writeText = async () => { throw new Error("Permission denied"); };
    $("share-run").click();
    await until(() => document.activeElement.matches("input[readonly]"));
    return [$("open-run").href, copied, document.activeElement.value];
  })()`);
  assert.equal(copied, link);
  assert.equal(fallback, link);
  const { pathname, hash } = new URL(link);
  assert.equal(pathname, "/play");
  assert.deepEqual(await decode(hash), {
    version: currentVersion, file: "counter.mori", source: examples.counter.source, args: [], input: "", mode: "test", seed,
  });
  const shared = await visit(pathname + hash);
  assert.equal(await shared('$("seed-text").textContent'), `Replaying seed ${seed}`);
  const output = await shared(`(async () => {
    $("test").click();
    await ended();
    return $("pane").textContent;
  })()`);
  assert.ok(output.includes(`in run 1 of 1 (seed ${seed})`));
});

test("fixing the race never offers to run it as it was", async () => {
  const page = await visit("/", { width: 1280, height: 720 });
  await runRace(page, "run");
  const labels = await page(`(async () => {
    const seen = new Set();
    const buttons = document.querySelector('[aria-labelledby="race-title"]');
    const look = () => buttons.querySelectorAll("button").forEach((b) => seen.add(b.textContent.trim()));
    new MutationObserver(look).observe(buttons, { childList: true, subtree: true });
    $("fix").click();
    await until(() => $("original")?.disabled === false);
    return [...seen];
  })()`);
  assert.deepEqual(labels, ["Run the original race"]);
});

test("a failed retest cannot leave the old tree and its actions on the fixed program", async () => {
  const page = await visit("/");
  await runRace(page, "run");
  // Simulate a worker failure after the first batch of schedules completed.
  await page(`Worker.prototype.postMessage = function () {
    this.dispatchEvent(new MessageEvent("message", { data: { type: "failed", message: "Test interrupted" } }));
  }; undefined`);
  const result = await runRace(page, "fix");
  assert.match(result.report, /Test interrupted/);
  assert.deepEqual([result.passed, result.failed], [0, 0]);
  assert.ok(await page('!$("why") && !$("share-run") && $("report").checkVisibility()'));
});

test("a replay that fails, or whose seed passes, shows why", async () => {
  const page = await visit("/");
  const raced = await runRace(page, "run");
  assert.equal(await page('$("report").checkVisibility()'), false);
  // This seed gives a schedule that loses no update.
  await page(`globalThis.post = Worker.prototype.postMessage;
    Worker.prototype.postMessage = function (message) {
      post.call(this, { ...message, seed: "0000000000000001" });
    }; undefined`);
  const passed = await runRace(page, "replay");
  assert.match(passed.story, /^Seed [0-9a-f]{16} didn’t reproduce the lost update/);
  assert.match(passed.report, /1 passed, 0 failed/);
  assert.ok(await page('$("report").checkVisibility()'));
  await page(`Worker.prototype.postMessage = function () {
    this.dispatchEvent(new MessageEvent("message", { data: { type: "failed", message: "Test interrupted" } }));
  }; undefined`);
  const broken = await runRace(page, "replay");
  assert.match(broken.story, /couldn’t finish/);
  assert.match(broken.report, /Test interrupted/);
  assert.ok(await page('$("report").checkVisibility()'));
  // The run that found the race is still there to replay, and the output folds away again.
  await page("Worker.prototype.postMessage = post; undefined");
  const replayed = await runRace(page, "replay");
  assert.deepEqual([replayed.passed, replayed.failed], [raced.passed, 1]);
  assert.equal(await page('$("report").checkVisibility()'), false);
});

test("a page says so when Mori cannot load", async () => {
  const broken = await serve(root + "playground/dist", "/mori/main.bc.wasm.assets/");
  try {
    const address = `http://127.0.0.1:${broken.address().port}`;
    const wait = `const until = async (holds) => {
      for (const end = Date.now() + 5000; !holds();) {
        if (Date.now() > end) throw new Error("waited too long for " + holds);
        await new Promise((resolve) => setTimeout(resolve, 20));
      }
    };`;
    const front = await open(chrome, address + "/");
    const said = await front(`(async () => { ${wait}
      const run = () => document.getElementById("run");
      await until(() => !run().disabled);
      run().click();
      await until(() => document.getElementById("report") && !run().disabled);
      return [document.getElementById("story").textContent, document.getElementById("report").textContent];
    })()`);
    assert.match(said[0], /^The simulation couldn’t finish here/);
    assert.match(said[1], /^Mori could not run here: ./);
    const play = await open(chrome, address + "/play");
    await play(`(async () => { ${wait}
      await until(() => document.getElementById("status").textContent.startsWith("Mori could not be loaded: "));
    })()`);
  } finally {
    broken.close();
  }
});

test("the reference's first Tab stop skips to the page", async () => {
  const page = await visit("/docs/std/json", { width: 1280, height: 720 });
  const link = await page(`(() => {
    const first = document.querySelector("a, button, input");
    const hidden = first.getBoundingClientRect().width;
    first.focus();
    return { to: first.getAttribute("href"), hidden, shown: first.getBoundingClientRect().width };
  })()`);
  assert.equal(link.to, "#reference");
  assert.ok(link.hidden <= 1 && link.shown > 50, JSON.stringify(link));
});

test("a phone shows the lost update and its fix without scrolling down to the full program", async () => {
  const page = await visit("/", { width: 390, height: 844 });
  const client = () => page(`(() => {
    const box = $("client").getBoundingClientRect();
    return {
      visible: box.top >= document.querySelector("header").getBoundingClientRect().bottom && box.bottom <= innerHeight,
      lines: [...$("client").children].map((line) => line.textContent.trim()),
    };
  })()`);
  await runRace(page, "run");
  assert.deepEqual(await client(), { visible: true, lines: ["let seen = counter.get()", "counter.set(seen + 1)"] });
  await runRace(page, "fix");
  assert.deepEqual(await client(), {
    visible: true,
    lines: ["− let seen = counter.get()", "− counter.set(seen + 1)", "+ counter.add(1)"],
  });
});

test("the front page leads to the tour, the library and the commands that replay its race", async () => {
  const page = await visit("/");
  const links = await page(`[...document.querySelectorAll("main a")].map((a) => a.getAttribute("href"))`);
  for (const href of ["/docs/tour", "/docs#explore", "/play?example=counter"]) assert.ok(links.includes(href), href);
  const playground = await visit("/play");
  assert.equal(await playground(`document.querySelector('header a[href="/docs/std"]').target`), "_blank");
  // The commands on the page do what it says of them.
  const docs = await visit("/docs");
  const commands = await docs(`[...document.querySelectorAll("#explore pre")].map((pre) => pre.textContent)`);
  const run = (command) => {
    const args = command.replace(/^dune exec mori -- /, "").split(" ");
    try {
      return { status: 0, out: execFileSync(root + "_build/default/bin/main.exe", args, { cwd: root, encoding: "utf8" }) };
    } catch (error) {
      return { status: error.status, out: error.stdout };
    }
  };
  const [first, replay] = commands.slice(0, 2).map(run);
  assert.deepEqual([first.status, replay.status], [1, 1]);
  const seed = /--seed ([0-9a-f]{16})/.exec(commands[1])[1];
  assert.match(first.out, new RegExp(`in run \\d+ of 100 \\(seed ${seed}\\)`));
  assert.match(replay.out, new RegExp(`in run 1 of 1 \\(seed ${seed}\\)`));
  assert.equal(run(commands[0].replace("counter", "counter-fixed")).status, 0);
  assert.match(commands[2], /--explore/);
});

test("the gate: a shared link to M9's race replays its failure in a fresh tab", async () => {
  const source = /cat > race\.mori <<'MORI'\n([^]*?)\n  > MORI/
    .exec(read("test/cram/simulate.t"))[1]
    .replaceAll(/^  > ?/gm, "")
    .concat("\n");
  const seed = "b9c770958d86303f";
  const link = await encode({
    version: currentVersion, file: "race.mori", source, args: ["a", "b"], input: "in\n", mode: "test", seed,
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
  // The failing run's link keeps its original program, even after edits to all fields.
  const shared = await page(`(async () => {
    edit(document.querySelector("#editor textarea"), "print(1)");
    edit($("file"), "edited.mori");
    edit($("input"), "edited input");
    edit($("args"), "edited args");
    await until(() => $("reset"));
    $("share-run").click();
    await until(() => location.hash.length > 5 && /ink/.test($("status").textContent)); return location.hash })()`);
  const original = await decode(shared);
  assert.deepEqual(original, { ...(await decode(link)), version: original.version });
  const edited = await page(`(async () => {
    const before = location.hash;
    $("share").click();
    await until(() => location.hash !== before);
    return location.hash;
  })()`);
  assert.deepEqual(await decode(edited), {
    version: original.version, file: "edited.mori", source: "print(1)", mode: "test",
    args: ["edited args"], input: "edited input", seed: "",
  });
});

test("formatting an already formatted program keeps its type error and working fix", async () => {
  const page = await visit("/play?example=parse");
  await page(`until(() => document.querySelector("#problems a"))`);
  assert.equal(await page(`document.querySelector("#problems a").href`),
    "https://github.com/YoCodingJosh/mori/blob/main/docs/errors/E0050.md");
  const output = await page(`(async () => {
    const fix = () => [...document.querySelectorAll("#problems button")].find((b) => b.textContent.startsWith("Fix"));
    await until(fix);
    $("format").click();
    await until(() => $("status").textContent === "Formatted");
    fix().click();
    await until(() => $("problems").children.length === 0);
    $("run").click();
    await until(() => $("status").textContent.startsWith("Finished"));
    return $("pane").textContent;
  })()`);
  assert.equal(output, "ada\n");
});

test("a fix and formatting can be undone and redone", async () => {
  const source = 'let total = 10\n  - 4\nprint( "#{total}" )\n\n\n\n';
  const page = await writing(source);
  const seen = await page(`(async () => {
    const seen = [area.value];
    const fix = () => document.querySelector("#problems li > div button");
    await until(fix);
    fix().click();
    seen.push(area.value);
    await until(() => $("problems").children.length === 0);
    $("format").click();
    await until(() => $("status").textContent === "Formatted");
    seen.push(area.value);
    for (const command of ["undo", "undo", "redo", "redo"]) {
      document.execCommand(command);
      seen.push(area.value);
    }
    return seen;
  })()`);
  const fixed = 'let total = 10 -\n  4\nprint( "#{total}" )\n\n\n\n';
  const formatted = 'let total = 10 - 4\nprint("#{total}")\n';
  assert.deepEqual(seen, [source, fixed, formatted, fixed, source, fixed, formatted]);
});

test("the default example explains which button runs a test, even after choosing Run", async () => {
  const page = await visit("/play", { width: 375, height: 667 });
  assert.match(await page('$("guide").textContent'), /Test.*race/);
  await page('$("run").click(); ended()');
  assert.match(await page('$("status").textContent'), /^Not run.*Test/);
  assert.match(await page('$("guide").textContent'), /Test.*race/);
  assert.ok(await page('$("guide").getBoundingClientRect().bottom <= innerHeight'));
});

test("output of an earlier program says so until the program runs again", async () => {
  const source = 'let total = 10\n  - 4\nprint("#{total}")\n';
  const page = await writing(source);
  const seen = await page(`(async () => {
    const seen = {};
    const notice = async () => { await drawn(); return $("outdated")?.textContent.trim() ?? null; };
    const run = async (id = "run") => { $(id).click(); await drawn(); await ended(); };
    seen.before = await notice();
    await run();
    seen.first = [$("pane").textContent, await notice()];
    // The fix changes the code, and a new check of it must not make the old output look new.
    const fix = [...document.querySelectorAll("#problems button")].find((b) => b.textContent.startsWith("Fix"));
    fix.click();
    seen.fixed = [$("pane").textContent, await notice()];
    await until(() => $("problems").children.length === 0);
    seen.rechecked = await notice();
    const good = area.value;
    document.execCommand("undo");
    seen.undone = [area.value, await notice()];
    await until(() => $("problems").children.length > 0);
    document.querySelector("#problems li > div button").click();
    await run();
    seen.second = [$("pane").textContent, await notice()];
    // Each input counts, and putting it back clears the notice.
    seen.inputs = [];
    for (const field of ["args", "input", "file"]) {
      const old = $(field).value;
      edit($(field), "other.mori");
      const changed = await notice();
      edit($(field), old);
      seen.inputs.push([changed !== null, await notice()]);
    }
    // Formatting changes the text too.
    edit(area, good.replace("print(", "print( "));
    await run();
    $("format").click();
    await until(() => $("status").textContent === "Formatted");
    seen.formatted = await notice();
    // The other views are of the code as it is now.
    $("tab-core").click();
    seen.view = await notice();
    // An old error is not taken for one in the new code.
    edit(area, "let n: Int = true\\n");
    await run();
    seen.error = [$("pane").textContent.includes("error[") , await notice()];
    edit(area, "let n: Int = 1\\n");
    seen.corrected = [$("pane").textContent.includes("error["), await notice()];
    pick("hello");
    await drawn();
    seen.picked = [$("pane").textContent, await notice()];
    return seen;
  })()`);
  const notice = "Previous run · code or inputs changed";
  assert.deepEqual(seen, {
    before: null,
    first: ["10\n", null],
    fixed: ["10\n", notice],
    rechecked: notice,
    undone: [source, null],
    second: ["6\n", null],
    inputs: [[true, null], [true, null], [true, null]],
    formatted: notice,
    view: null,
    error: [true, null],
    corrected: [true, notice],
    picked: ["", null],
  });
});

test("an edit during a run marks its output, and the run's link keeps what ran", async () => {
  const source = "print(\"1\")\nfor _ in 0..<9000000000 {\n}\n";
  const page = await writing(source);
  const seen = await page(`(async () => {
    const seen = {};
    $("run").click();
    await until(() => $("status").textContent === "Running");
    seen.running = $("outdated") === null;
    type("// more");
    await until(() => $("outdated"));
    $("stop").click();
    await until(() => $("status").textContent === "Stopped");
    seen.stopped = $("outdated") !== null;
    pick("counter");
    $("test").click();
    await until(() => $("share-run"));
    seen.ran = area.value;
    seen.failed = $("outdated") === null;
    edit(area, 'print("2")');
    await until(() => $("outdated"));
    $("share-run").click();
    await until(() => /ink/.test($("status").textContent) && location.hash.length > 5);
    seen.link = location.hash;
    $("share").click();
    await until(() => location.hash !== seen.link);
    seen.current = location.hash;
    return seen;
  })()`);
  assert.deepEqual([seen.running, seen.stopped, seen.failed], [true, true, true]);
  const failing = await decode(seen.link);
  assert.equal(failing.source, seen.ran);
  assert.match(failing.seed, /^[0-9a-f]{16}$/);
  assert.equal((await decode(seen.current)).source, "print(\"2\")");
  // Replaying from the link gives the failure as it was, with no notice.
  const replay = await visit("/play" + seen.link);
  const replayed = await replay(`(async () => { $("test").click();
    await until(() => $("status").textContent.startsWith("Ended"));
    return [$("pane").textContent.includes("seed ${failing.seed}"), $("outdated") === null] })()`);
  assert.deepEqual(replayed, [true, true]);
});

test("switching examples keeps edits until the reader resets them", async () => {
  const page = await visit("/play?example=hello");
  const draft = await page(`(async () => {
    const area = document.querySelector("#editor textarea");
    edit(area, "print(2)");
    edit($("file"), "mine.mori");
    edit($("args"), "one\\ntwo\\n");
    edit($("input"), "three");
    pick("tally");
    await until(() => $("file").value === "tally.mori");
    pick("hello");
    await until(() => $("example").value === "hello" && $("file").value !== "tally.mori");
    return [area.value, $("file").value, $("args").value, $("input").value];
  })()`);
  assert.deepEqual(draft, ["print(2)", "mine.mori", "one\ntwo\n", "three"]);
  const reset = await page(`(async () => {
    $("reset").click();
    await until(() => !$("reset"));
    pick("tally");
    await until(() => $("file").value === "tally.mori");
    pick("hello");
    await until(() => $("file").value === "hello.mori");
    return [document.querySelector("#editor textarea").value, $("args").value, $("input").value];
  })()`);
  assert.deepEqual(reset, [examples.hello.source, "", ""]);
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
  const link = await encode({ version: currentVersion, source: "for _ in 0..<9000000000 {\n}\n", mode: "run" });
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

/** Opens a program in the editor, with `type` and `press`, which act as the keyboard does. */
async function writing(source, viewport) {
  const page = await visit("/play" + (await encode({ version: currentVersion, source, mode: "run" })), viewport);
  await page(`
    globalThis.area = document.querySelector("#editor textarea");
    area.focus();
    area.setSelectionRange(area.value.length, area.value.length);
    globalThis.type = (text) => { for (const c of text) document.execCommand("insertText", false, c); };
    globalThis.press = (key, more) =>
      area.dispatchEvent(new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true, ...more }));
    globalThis.offered = () => [...document.querySelectorAll("#completions li")].map((li) => li.textContent.trim());
    // The page draws just after a key, and an old list may still be there.
    globalThis.drawn = () => new Promise((resolve) => setTimeout(resolve));
    globalThis.listed = async () => { await drawn(); await until(() => $("completions")); };
    undefined`);
  return page;
}

test("stopping while Mori loads again, or switching examples then, leaves the page usable", async () => {
  const link = await encode({ version: currentVersion, source: "for _ in 0..<9000000000 {\n}\n", mode: "run" });
  const page = await visit("/play" + link);
  const seen = await page(`(async () => {
    // Each stop starts a new worker, so the next request waits for it to load.
    for (let i = 0; i < 3; i++) {
      $("run").click();
      await until(() => $("status").textContent === "Running");
      $("stop").click();
      await until(() => $("stop").hidden);
    }
    $("run").click();
    for (const name of ["hello", "counter", "hello"]) {
      pick(name);
      await new Promise((resolve) => setTimeout(resolve, 5));
    }
    $("run").click();
    await ended();
    return { status: $("status").textContent, stop: $("stop").hidden };
  })()`);
  assert.match(seen.status, /^Finished/);
  assert.equal(seen.stop, true);
});

test("a name is completed as it is typed, by the keyboard or a click", async () => {
  const page = await writing("// 森\ntype Leaf = { width: Int, height: Int }\nlet leaf = Leaf { width: 1, height: 2 }\n");
  const seen = await page(`(async () => {
    const seen = {};
    type("print(leaf.");
    await listed();
    seen.fields = offered().slice(0, 2);
    type("w");
    await until(() => offered().length === 1);
    seen.says = document.querySelector("#completions + div").textContent.trim();
    seen.active = document.getElementById(area.getAttribute("aria-activedescendant")).textContent.trim();
    press("Tab");
    seen.tab = area.value.split("\\n").at(-1);
    type(")\\nle");
    await listed();
    seen.names = offered();
    press("ArrowDown");
    press("ArrowUp");
    press("Enter");
    seen.enter = area.value.split("\\n").at(-1);
    await drawn();
    seen.closed = $("completions") === null;
    type(".");
    await listed();
    document.querySelectorAll("#completions li")[1].click();
    seen.click = area.value.split("\\n").at(-1);
    return seen;
  })()`);
  assert.deepEqual(seen.fields, ["height", "width"]);
  assert.equal(seen.says, "Int");
  assert.equal(seen.active, "width");
  assert.equal(seen.tab, "print(leaf.width");
  assert.deepEqual(seen.names, ["leaf", "Leaf", "let"]);
  assert.equal(seen.enter, "leaf");
  assert.ok(seen.closed);
  assert.equal(seen.click, "leaf.width");
});

test("completing a method that takes nothing calls it", async () => {
  const page = await writing('let text = "Mori"\ntype Leaf = { width: Int }\nlet leaf = Leaf { width: 1 }\n');
  const seen = await page(`(async () => {
    const seen = {};
    const start = area.value;
    const line = () => area.value.split("\\n").at(-1);
    // Writes the text around the cursor, and then what is typed.
    const around = (before, after, typed) => {
      area.select();
      document.execCommand("insertText", false, start + before + after);
      area.setSelectionRange(start.length + before.length, start.length + before.length);
      type(typed);
      return listed();
    };
    const caret = () => area.selectionStart - start.length;
    await around("print(", ")", "text.up");
    press("Enter");
    seen.enter = [line(), caret()];
    document.execCommand("undo");
    seen.undone = line();
    await around("print(", ")", "text.up");
    document.querySelector("#completions li").click();
    seen.click = [line(), caret()];
    $("run").click();
    await until(() => $("status").textContent.startsWith("Finished"));
    seen.printed = $("pane").textContent;
    await around("print(", ")", "text.up");
    press("Escape");
    seen.escaped = [line(), $("completions") === null || (await drawn(), $("completions") === null)];
    await around("print(text.", "())", "up");
    press("Tab");
    seen.called = line();
    await around("print(text.", "per)", "up");
    press("Tab");
    seen.middle = line();
    await around("print(", ")", "text.repea");
    press("Tab");
    seen.takes = line();
    await around("print(", ")", "leaf.wi");
    press("Tab");
    seen.field = line();
    // Enter still only ends the line after a whole name.
    await around("print(", ")", "text.upper");
    press("Enter");
    seen.whole = area.value.slice(start.length);
    return seen;
  })()`);
  assert.deepEqual(seen, {
    enter: ["print(text.upper())", 18],
    undone: "print(text.up)",
    click: ["print(text.upper())", 18],
    printed: "MORI\n",
    escaped: ["print(text.up)", true],
    called: "print(text.upper())",
    middle: "print(text.upperper)",
    takes: "print(text.repeat)",
    field: "print(leaf.width)",
    whole: "print(text.upper\n)",
  });
});

test("an import is completed a directory at a time", async () => {
  const page = await writing("");
  const seen = await page(`(async () => {
    type("import l");
    await listed();
    press("Enter");
    await until(() => offered().includes("inflect"));
    press("Tab");
    return area.value;
  })()`);
  assert.equal(seen, "import lib/inflect");
});

test("completion keeps out of the way", async () => {
  const page = await writing("let count = 1\nlet counter = 2\n");
  const seen = await page(`(async () => {
    const seen = {};
    const settled = () => new Promise((r) => setTimeout(r, 400));
    // A new name, a comment, a string, a number and a range have nothing to complete.
    for (const text of ["let ne", "// co", '"co', "12", "1.", "0..", "a / "]) {
      type(text);
      await settled();
      if ($("completions")) (seen.unwanted ??= []).push([text, offered().length]);
      press("Escape");
      area.select();
      document.execCommand("insertText", false, "let count = 1\\nlet counter = 2\\n");
    }
    // Escape closes the list for that name, and Tab then indents rather than completes.
    type("cou");
    await listed();
    press("Escape");
    type("n");
    await settled();
    seen.dismissed = $("completions") === null;
    // It can be asked for again.
    press(" ", { code: "Space", ctrlKey: true });
    await listed();
    seen.again = offered();
    // A whole name is no reason for Enter to do anything but end the line.
    type("t");
    await until(() => offered()[0] === "count");
    press("Enter");
    seen.enter = area.value.endsWith("\\ncount\\n");
    // Undo takes back a completion.
    type("coun");
    await listed();
    press("ArrowDown");
    press("Tab");
    const completed = area.value;
    document.execCommand("undo");
    seen.undone = [completed, area.value].map((text) => text.split("\\n").at(-1));
    return seen;
  })()`);
  assert.deepEqual(seen, { dismissed: true, again: ["count", "counter"], enter: true, undone: ["counter", "coun"] });
});

test("the pointer explains the code it rests on, and Ctrl+I the code at the cursor", async () => {
  const source = '/// Adds `n` to 森.\nfn bump(_ n: Int) -> Int { n + 1 }\n\nlet two = bump(1)\n';
  const page = await writing(source);
  const seen = await page(`(async () => {
    const seen = {};
    const copy = document.querySelector("#editor .color");
    const at = area.value.lastIndexOf("bump") + 2;
    // Where the page drew that letter.
    const walker = document.createTreeWalker(copy, NodeFilter.SHOW_TEXT);
    let before = 0, node;
    while ((node = walker.nextNode()) && before + node.length <= at) before += node.length;
    const range = document.createRange();
    range.setStart(node, at - before);
    range.setEnd(node, at - before + 1);
    const box = range.getBoundingClientRect();
    const move = (x, y) => area.dispatchEvent(new PointerEvent("pointermove",
      { pointerType: "mouse", clientX: x, clientY: y, bubbles: true }));
    move(box.x + box.width / 2, box.y + box.height / 2);
    await until(() => $("explanation"));
    seen.bump = [...$("explanation").children].map((p) => p.textContent.trim());
    const shown = $("explanation").getBoundingClientRect();
    seen.above = shown.bottom <= box.top;
    move(box.x + 400, box.y);
    await until(() => !$("explanation"));
    area.setSelectionRange(at - 6, at - 6);
    press("i", { ctrlKey: true });
    await until(() => $("explanation"));
    press("Escape");
    await until(() => !$("explanation"));
    area.setSelectionRange(area.value.indexOf("two"), area.value.indexOf("two"));
    press("i", { ctrlKey: true });
    await until(() => $("explanation"));
    seen.two = $("explanation").textContent.trim();
    return seen;
  })()`);
  assert.deepEqual(seen, {
    bump: ["fn bump(_ n: Int) -> Int", "Adds n to 森."], above: true, two: "two: Int",
  });
});

test("questions neither stop a run nor lose a check", async () => {
  const page = await writing('print("before")\nfor _ in 0..<9000000000 {\n}\n');
  const seen = await page(`(async () => {
    const seen = {};
    $("run").click();
    await until(() => $("pane").textContent === "before\\n");
    type("pri");
    press("i", { ctrlKey: true });
    await new Promise((r) => setTimeout(r, 600));
    seen.running = $("status").textContent;
    seen.quiet = $("completions") === null;
    $("stop").click();
    await until(() => $("status").textContent === "Stopped");
    area.select();
    type('let n: Int = "a"');
    for (let i = 0; i < 40; i++) {
      press("i", { ctrlKey: true });
      await new Promise((r) => setTimeout(r, 20));
    }
    await until(() => $("problems").children.length === 1);
    return seen;
  })()`);
  assert.deepEqual(seen, { running: "Running", quiet: true });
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
    pick("todo-cli");
    await until(() => $("file").value === "todo-cli.mori");
    return [location.search, document.querySelector("#editor textarea").value];
  })()`);
  assert.deepEqual(opened, ["?example=todo-cli", examples["todo-cli"].source]);
});

test("a run that is replaced says nothing more", async () => {
  const source = "for _ in 0..<9000000000 {\n}\n";
  const page = await visit("/play" + (await encode({ version: currentVersion, source, mode: "run" })));
  const after = await page(`(async () => {
    $("run").click();
    await until(() => $("status").textContent === "Running");
    pick("hello");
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

test("each install button copies its own commands or selects them when the clipboard is blocked", async () => {
  const page = await visit("/", { width: 320, height: 640 });
  for (const name of ["install", "queue"]) {
    const [commands, copied, selected] = await page(`(async () => {
      const button = $("copy-${name}");
      const code = $("commands-${name}");
      button.scrollIntoView();
      await until(() => !button.closest("astro-island").hasAttribute("ssr"));
      let copied;
      navigator.clipboard.writeText = async (value) => { copied = value; };
      button.click();
      await until(() => button.textContent.includes("Copied"));
      navigator.clipboard.writeText = async () => { throw new Error("Permission denied"); };
      button.click();
      await until(() => document.activeElement === code && $("status-${name}").textContent.includes("manually"));
      return [code.textContent, copied, window.getSelection().toString()];
    })()`);
    assert.match(commands, name === "install" ? /git clone.* && cd mori/ : /job-queue < examples\/job-queue\.in/);
    assert.equal(copied, commands, name);
    assert.equal(selected, commands, name);
  }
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
    highlight('let a = "x#{b}#{c}!" // c'),
    '<span class="t-keyword">let</span> a = <span class="t-string">"x</span>#{b}#{c}<span class="t-string">!"</span> <span class="t-comment">// c</span>',
  );
  // `within` is a keyword only after a call.
  assert.equal(
    highlight("f(within) within 1s"),
    'f(within) <span class="t-keyword">within</span> <span class="t-number">1s</span>',
  );
});
