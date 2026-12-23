// The race on the front page, run by Mori itself: what the trees show is what the test printed.

import { Mori } from "./client.js";
import { Forest } from "./forest.js";
import { highlight } from "./highlight.js";

const RUNS = 100;
const $ = (id) => document.getElementById(id);
const forest = new Forest($("forest"), RUNS);
const sources = fetch("/examples.json").then((response) => response.json());

// Loading starts early but not first, so the page draws before it.
let mori;
const load = () => (mori ??= new Mori());
if (document.readyState === "complete") load();
else addEventListener("load", load);

let program = "counter";
let seed = "";

function say(story, label) {
  $("story").textContent = story;
  $("forest").setAttribute("aria-label", label ?? story);
}

function report(text, failed) {
  $("report").hidden = false;
  $("report").textContent = text;
  $("report").classList.toggle("failed", failed);
}

/** Runs the test, all of its schedules or only the one `seed` gives. */
async function run(only = "") {
  const buttons = document.querySelectorAll(".run button");
  for (const button of buttons) button.disabled = true;
  let written = "";
  try {
    const examples = await sources;
    $("source").innerHTML = highlight(examples[program].source);
    const answer = await load().ask(
      { op: "test", file: "counter.mori", source: examples[program].source, seed: only },
      { onOutput: (_, text) => (written += text) },
    );
    if (answer.exit === undefined) throw new Error(answer.failed ?? answer.error ?? "it was stopped");
    const failing = /in run (\d+) of \d+ \(seed ([0-9a-f]{16})\)/.exec(written);
    if (only) {
      report(written, true);
      say(`Seed ${only} breaks it again, the same way. It will on your machine, and in CI.`);
    } else if (failing) {
      const number = Number(failing[1]);
      seed = failing[2];
      await forest.show({ passed: number - 1, failed: true });
      report(written, true);
      say(
        `Run ${number} failed after ${number - 1} passed. Both clients read the counter before either wrote it back, so one update was lost.`,
      );
      $("replay").hidden = $("fix").hidden = false;
    } else {
      await forest.show({ passed: RUNS, failed: false });
      report(written, false);
      say("All 100 schedules pass. The counter now adds in one message, so nothing can come between.");
    }
  } catch (error) {
    report(`Mori could not run here: ${error.message}`, true);
  } finally {
    for (const button of buttons) button.disabled = false;
  }
}

$("run").addEventListener("click", () => run());
$("replay").addEventListener("click", () => run(seed));
$("fix").addEventListener("click", () => {
  program = "counter-fixed";
  $("open").href = `/play?example=${program}`;
  $("replay").hidden = $("fix").hidden = true;
  run().then(() => $("run").focus({ preventScroll: true }));
});
