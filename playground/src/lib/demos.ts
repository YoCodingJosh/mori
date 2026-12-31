// Run the small homepage examples at build time. Their controls need no additional
// WebAssembly worker and can't interrupt a test running in the forest.
import { execFileSync, spawnSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import reference from "../generated/std.json";
import type { Diagnostic } from "./mori.ts";
import { sourceOf } from "./programs.ts";
import { encode } from "./share.ts";
import { applyFix } from "./text.ts";

const mori = resolve("../_build/default/bin/main.exe");

export function chatRoom() {
  const test = 'test "a crashed room restarts empty"';
  const output = execFileSync(mori, ["test", "../examples/chat-room.mori"], { encoding: "utf8" });
  const result = output.split("\n").find((line) => line.startsWith(test));
  // Only send the browser the three excerpts from the test that produced this result.
  const body = sourceOf("chat-room").split(test)[1]?.split("\n}")[0] ?? "";
  const calls = body
    .split("\n")
    .map((line) => line.trim())
    .filter((line) => /^(let |assert |send |sim\.)/.test(line));
  const whisper = calls.findIndex((line) => line.startsWith("send room.whisper"));
  const join = calls.findIndex((line) => line.startsWith("let late ="));
  if (!result || whisper < 1 || join <= whisper) throw new Error("Missing chat room supervision test");
  const excerpts = {
    ready: calls.slice(0, whisper).join("\n"),
    restarted: calls.slice(whisper, join).join("\n"),
    joined: calls.slice(join).join("\n"),
  };
  return { excerpts, result };
}

/** The limiter starts full. Spend enough tokens to reach each possible starting state,
 * then ask the real program what the next action does. All waits are whole seconds. */
export function rateLimiter() {
  return [0, 1, 2, 3].map((tokens) => {
    const run = (action: string) =>
      execFileSync(mori, ["run", "../examples/rate-limiter.mori"], {
        input: `try ${3 - tokens}\n${action}\n`,
        encoding: "utf8",
      });
    const wait = (duration: string) => {
      const remaining = /([0-3]) of 3 tokens left/.exec(run(`wait ${duration}`));
      if (!remaining) throw new Error("Unexpected token count from rate-limiter.mori");
      return Number(remaining[1]);
    };
    const send = /try 5: ([+-]{5})\n0 of 3 tokens left/.exec(run("try 5"))?.[1];
    if (!send) throw new Error("Five requests should empty the rate limiter");
    return { send, second: wait("1s"), hour: wait("1h") };
  });
}

/** Check the typo, apply Mori's own edit, and run the corrected sample in isolation. */
export async function typo() {
  const file = "parse.mori";
  const source = sourceOf("parse");
  const result = spawnSync(mori, ["check", "--json", file], {
    cwd: resolve("src/samples"),
    encoding: "utf8",
  });
  if (result.error) throw result.error;
  if (result.status !== 1) throw new Error(`Expected a type error in ${file}. ${result.stderr}`);
  const problems: Diagnostic[] = JSON.parse(result.stdout);
  const problem = problems[0];
  const fix = problem?.fixes[0];
  if (
    problems.length !== 1 ||
    problem?.code !== "E0050" ||
    problem.fixes.length !== 1 ||
    fix?.edits.length !== 1 ||
    fix.edits[0]?.file !== file
  ) {
    throw new Error(`Expected one field correction for ${file}`);
  }
  const fixed = applyFix(source, fix);
  const directory = mkdtempSync(join(tmpdir(), "mori-typo-"));
  try {
    writeFileSync(join(directory, file), fixed);
    const output = execFileSync(mori, ["run", file], { cwd: directory, encoding: "utf8" });
    const hash = await encode({ version: reference.version, file, source: fixed, mode: "run" });
    return { source, problem, output, fixedLink: "/play" + hash };
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
}
