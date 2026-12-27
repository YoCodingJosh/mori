// Mori in a real browser's worker, against what the `mori` command prints (D0142):
//   cd playground && npm run build && npm test

import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { after, before, test } from "node:test";
import { fileURLToPath } from "node:url";
import { launch, open, serve } from "./chrome.mjs";

const root = fileURLToPath(new URL("../../", import.meta.url));
const built = root + "_build/default/";
const read = (path) => readFileSync(root + path, "utf8");

let chrome, server, evaluate;

before(async () => {
  server = await serve(root + "playground/dist");
  chrome = await launch();
  evaluate = await open(chrome, `http://127.0.0.1:${server.address().port}/play`);
  await evaluate(`(async () => {
    while (!("ready" in document.body.dataset)) await new Promise((r) => setTimeout(r, 20));
  })()`);
});

after(async () => {
  await chrome?.close();
  server?.close();
});

/** Asks Mori in the page, and gives its answer with the output the program wrote. */
const ask = (request, options = {}) =>
  evaluate(`(async () => {
    const written = { stdout: "", stderr: "" };
    const onOutput = (stream, text) => { written[stream] += text; };
    const answer = await mori.ask(${JSON.stringify(request)},
      { onOutput, ...${JSON.stringify(options)} });
    return { ...answer, ...written };
  })()`);

const run = (source, options) => ask({ op: "run", source }, options);

/** What the `mori` command prints, whatever its exit code. */
function mori(...args) {
  try {
    return execFileSync(built + "bin/main.exe", args, { cwd: root + "examples", encoding: "utf8", stdio: "pipe" });
  } catch (error) {
    return error.stdout;
  }
}

const race = /cat > race\.mori <<'MORI'\n([^]*?)\n  > MORI/
  .exec(read("test/cram/simulate.t"))[1]
  .replaceAll(/^  > ?/gm, "")
  .concat("\n");

test("the corpus prints what it should", async (t) => {
  const libraries = ["list-props", "chat-room"];
  const needs = {
    "url-shortener": "a network",
    "notes-service": "a network",
    "http-retry": "a network",
    "zlib-crc": "C",
    "firefly-jar": "C",
  };
  const modules = { "lib/inflect.mori": read("examples/lib/inflect.mori") };
  const names = readdirSync(root + "examples")
    .filter((file) => file.endsWith(".mori"))
    .map((file) => file.slice(0, -".mori".length));
  for (const name of names) {
    await t.test(name, { skip: needs[name] && `needs ${needs[name]}` }, async () => {
      const file = (extension) => {
        const path = `examples/${name}.${extension}`;
        return existsSync(root + path) ? read(path) : "";
      };
      const args = file("args").split("\n").slice(0, -1);
      const op = libraries.includes(name) ? "test" : "run";
      const source = file("mori");
      const answer = await ask({ op, file: `${name}.mori`, source, args, input: file("in"), modules });
      assert.equal(answer.stdout, file("out"), answer.stderr + (answer.report ?? "") + answer.failed);
      assert.equal(answer.exit, 0);
    });
  }
});

test("a seed replays the race the command finds", async () => {
  const seed = "b9c770958d86303f";
  const answer = await ask({ op: "test", file: "race.mori", source: race, seed });
  assert.match(answer.stdout, /left: {2}1\n {2}right: 2\n {2}in run 1 of 1 \(seed b9c770958d86303f\)/);
  assert.equal(answer.exit, 1);
  const all = await ask({ op: "test", file: "race.mori", source: race });
  assert.match(all.stdout, /in run 26 of 100 \(seed b9c770958d86303f\)/);
});

test("the fixed counter passes 1,000 simulated runs", async () => {
  const fixed = race
    .replace("  on set(_ n: Int) {\n    count = n\n  }", "  on add(_ n: Int) {\n    count = count + n\n  }")
    .replace("    let seen = counter.get()\n    counter.set(seen + 1)", "    counter.add(1)")
    .replace("runs: 100", "runs: 1000");
  const answer = await ask({ op: "test", source: fixed });
  assert.match(answer.stdout, /"no update is lost" \.\.\. ok \(1000 runs\)\n2 passed, 0 failed/);
});

test("the compiler's views are the command's", async () => {
  const source = read("examples/hello.mori");
  const views = { core: ["dump", "core"], nir: ["dump", "native"], c: ["build", "--emit-c"] };
  for (const [op, command] of Object.entries(views)) {
    const answer = await ask({ op, file: "hello.mori", source });
    assert.equal(answer.text, mori(...command, "hello.mori"));
  }
});

test("a program the native backend refuses says so where it does", async () => {
  const source = read("examples/plugin-sandbox.mori");
  const answer = await ask({ op: "c", file: "plugin-sandbox.mori", source });
  assert.equal(answer.text, undefined);
  assert.equal(answer.diagnostics[0].code, "E0108");
});

test("formatting and checking give text, diagnostics and fixes", async () => {
  assert.equal((await ask({ op: "format", source: "let  x=1\n" })).text, "let x = 1\n");
  const { diagnostics, report } = await ask({ op: "check", source: 'let x: Int = "a"\n' });
  assert.equal(diagnostics.length, 1);
  assert.match(report, /main\.mori:1:14/);
});

test("Run reports how many tests are available when there is nothing to run", async () => {
  const source = 'test "example" { assert true }\n';
  assert.equal((await run(source)).idleTests, 1);
  assert.equal((await run("")).idleTests, 0);
  assert.equal((await run('print("hello")\n')).idleTests, undefined);
  assert.equal((await ask({ op: "test", source })).idleTests, undefined);
});

test("stopping an endless loop keeps its output, and the next run works", async () => {
  const source = 'print("before")\nfor _ in 0..<9000000000 {\n}\n';
  const stopped = await evaluate(`(async () => {
    let seen = "";
    const answer = await mori.ask({ op: "run", source: ${JSON.stringify(source)} },
      { onOutput: (_, text) => { seen += text; if (seen.endsWith("\\n")) mori.stop(); } });
    return { ...answer, seen };
  })()`);
  assert.deepEqual(stopped, { stopped: "user", seen: "before\n" });
  assert.equal((await run('print("after")\n')).stdout, "after\n");
});

test("a program that runs too long or prints too much is stopped", async () => {
  assert.equal((await run("for _ in 0..<9000000000 {\n}\n", { timeout: 300 })).stopped, "timeout");
  const flood = await run('for _ in 0..<9000000000 {\n  print("flood")\n}\n');
  assert.equal(flood.stopped, "limit");
  assert.ok(flood.stdout.length < 1_100_000);
});

test("endless recursion crashes with a trace", async () => {
  const answer = await run("fn down(_ n: Int) -> Int {\n  1 + down(n + 1)\n}\n\nprint(\"#{down(0)}\")\n");
  assert.match(answer.stderr, /crash: the stack overflowed: more than 1000000 calls/);
  assert.match(answer.stderr, /in down\(_:\) \(\d+ times\)/);
  assert.equal(answer.exit, 101);
});

test("C is refused where it is declared", async () => {
  const source = read("examples/zlib-crc.mori");
  const answer = await ask({ op: "run", source });
  assert.equal(answer.diagnostics[0].code, "E0113");
  assert.match(answer.report, /the playground cannot call the C function/);
});

test("the network is an error a program can handle", async () => {
  const answer = await ask({ op: "run", file: "http-retry.mori", source: read("examples/http-retry.mori") });
  assert.match(answer.stderr, /error: the playground has no network/);
  assert.equal(answer.exit, 1);
});

test("sleeping takes the time it should", async () => {
  const source = read("examples/hello.mori") + "env.clock.sleep(for: 200ms)\n";
  const began = Date.now();
  const answer = await run(source);
  assert.equal(answer.exit, 0, answer.report + answer.stderr);
  assert.ok(Date.now() - began >= 200);
});

test("compile-time code that never ends, or would fill the memory, is stopped", async () => {
  const good = await run("const n = (1..=100).map { it * it }.sum()\nprint(\"#{n}\")\n");
  assert.equal(good.stdout, "338350\n");
  const huge = await run('const row = "ab".repeat(1_000_000_000_000)\nprint(row)\n');
  assert.match(JSON.stringify(huge), /used more than 1 GB of memory/);
  // A slow machine can take longer to reach Mori's limit than the page waits.
  const endless = await run(
    "fn spin(_ n: Int) -> Int { spin(n % 9 + 1) }\nconst a = spin(1)\nprint(\"#{a}\")\n",
    { timeout: 60_000 },
  );
  assert.match(JSON.stringify(endless), /had not finished after/);
});

test("env.random draws the browser's secure random bytes", async () => {
  const draw = `import std/random.{UrlSafe}
print(env.random.string(length: 1_000, from: UrlSafe))
`;
  const [one, two] = [await run(draw), await run(draw)];
  assert.match(one.stdout, /^[A-Za-z0-9_-]{1000}\n$/, one.report + one.stderr);
  assert.notEqual(one.stdout, two.stdout);
});

test("a value too long for the browser is Mori's own crash, where it was made", async () => {
  const growing = [
    ['"ab"', '"#{v}#{v}"'],
    ['"ab"', '[v, v, v].join("")'],
    ["[1]", "[v, v].flatten()"],
    ["3.to_big_int() ** 1_000_000", "v * v"],
  ];
  for (const [start, next] of growing) {
    const source = `var v = ${start}\nfor _ in 1..=40 {\n  v = ${next}\n}\nprint("#{v}")\n`;
    // Multiplying the longest numbers that do fit takes seconds.
    const loop = await run(source, { timeout: 60_000 });
    assert.equal(loop.error, undefined);
    assert.equal(loop.exit, 101);
    assert.equal(loop.stderr, "crash: out of memory\n  at main.mori:3:7\n");
  }
  const constant = await run(
    'fn grow(_ s: String) -> String { grow("#{s}#{s}") }\nconst big = grow("ab")\nprint(big)\n',
  );
  assert.match(constant.report, /E0095.*constant `big` failed while compiling: out of memory/);
  assert.match(constant.report, /it failed at main\.mori:1:39 in grow\(_:\)/);
  // The page goes on, with the worker it had.
  assert.equal((await run('print("still here")\n')).stdout, "still here\n");
});
