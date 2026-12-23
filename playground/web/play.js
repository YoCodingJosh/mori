import { Mori } from "./client.js";
import { Editor, positions } from "./editor.js";
import { decode, encode } from "./share.js";

const $ = (id) => document.getElementById(id);
const mori = new Mori();
const editor = new Editor($("editor"), { label: "Program", onChange: edited });

const examples = await fetch("/examples.json").then((response) => response.json());
const modules = { "lib/inflect.mori": examples.inflect.source };
let version = "";

/** What a link carries, besides the text in the page's fields. */
let mode = "run";
let seed = "";
let view = "output";
/** The seed of the run that failed last. */
let failing = "";
/** The check under way, which a run waits for, since asking for one stops the other. */
let checking = Promise.resolve();
let checkSoon;

const lines = (text) => (text === "" ? [] : text.replace(/\n$/, "").split("\n"));
const request = (op) => ({
  op,
  file: $("file").value.trim() || "main.mori",
  source: editor.value,
  args: lines($("args").value),
  input: $("input").value,
  seed,
  modules,
});

const status = (text) => ($("status").textContent = text);

// {1 What the page holds}

function setSeed(next) {
  seed = next;
  $("seeded").hidden = seed === "";
  $("seed-text").textContent = `Replaying seed ${seed}`;
}

function open(program) {
  mori.stop();
  editor.value = program.source;
  $("file").value = program.file;
  $("args").value = program.args.join("\n");
  $("input").value = program.input;
  $("inputs").open = program.args.length > 0 || program.input !== "";
  mode = program.mode;
  setSeed(program.seed ?? "");
  $("failure").hidden = true;
  $("pane").replaceChildren();
  prefer(mode);
  show("output");
  check();
}

// The button the program is for is the one that stands out.
function prefer(which) {
  $("run").classList.toggle("primary", which === "run");
  $("test").classList.toggle("primary", which === "test");
}

function edited() {
  clearTimeout(checkSoon);
  checkSoon = setTimeout(async () => {
    await check();
    if (view !== "output") show(view);
  }, 350);
}

// {1 Problems}

// Text whose `names` show as code.
const prose = (text) =>
  text.split("`").map((part, i) => {
    if (i % 2 === 0) return part;
    const name = document.createElement("code");
    name.textContent = part;
    return name;
  });

function problems(diagnostics) {
  const file = request("check").file;
  const at = positions(editor.value);
  const here = diagnostics.filter((d) => d.file === file);
  editor.mark(
    here.map((d) => ({
      start: at(d.span.start.offset),
      end: at(d.span.end.offset),
      severity: d.severity,
    })),
  );
  $("problems").replaceChildren(
    ...diagnostics.map((d) => {
      const item = document.createElement("li");
      item.className = d.severity;
      const go = document.createElement("button");
      go.className = "plain";
      go.append(`Line ${d.span.start.line}: `, ...prose(d.message));
      go.addEventListener("click", () => editor.goTo(at(d.span.start.offset)));
      item.append(go);
      const more = [d.label, ...d.notes, ...d.details.map((x) => `${x.heading}: ${x.text}`)];
      for (const text of more.filter(Boolean)) {
        const note = document.createElement("p");
        note.append(...prose(text));
        item.append(note);
      }
      for (const fix of d.fixes) {
        if (fix.edits.some((edit) => edit.file !== file)) continue;
        const button = document.createElement("button");
        button.append("Fix: ", ...prose(fix.title));
        button.addEventListener("click", () => apply(fix, at));
        item.append(button);
      }
      return item;
    }),
  );
}

// Every edit of a fix is to the text as it was checked, so the last goes first.
function apply(fix, at) {
  let text = editor.value;
  for (const { span, replacement } of fix.edits.toSorted(
    (a, b) => b.span.start.offset - a.span.start.offset,
  )) {
    text = text.slice(0, at(span.start.offset)) + replacement + text.slice(at(span.end.offset));
  }
  editor.rewrite(text);
}

function check() {
  clearTimeout(checkSoon);
  // A running program is not worth stopping for this. It checks again when it ends.
  if (mori.busy) return checking;
  const source = editor.value;
  checking = mori.ask(request("check"), { timeout: 3000 }).then((answer) => {
    if (answer.diagnostics && editor.value === source) problems(answer.diagnostics);
  });
  return checking;
}

// {1 Running}

function write(stream, text) {
  const pane = $("pane");
  let last = pane.lastElementChild;
  if (last?.className !== stream) {
    last = document.createElement("span");
    last.className = stream;
    pane.append(last);
  }
  last.append(text);
}

const stopped = {
  user: "Stopped",
  timeout: "Stopped after 10 seconds",
  limit: "Stopped after printing 1 MB",
};

async function run(which) {
  await checking;
  mode = which;
  prefer(which);
  select("output");
  $("pane").replaceChildren();
  $("failure").hidden = true;
  $("notice").hidden = !/\bMori\.eval\b/.test(editor.value);
  $("notice").textContent =
    "The playground does not enforce the byte budget of Mori.eval. It does enforce the reduction budget.";
  $("stop").hidden = false;
  status(which === "test" ? "Testing" : "Running");
  let written = "";
  const began = performance.now();
  const answer = await mori.ask(request(which), {
    onOutput: (stream, text) => {
      written += text;
      write(stream, text);
    },
  });
  const took = `${Math.max(1, Math.round(performance.now() - began))} ms`;
  $("stop").hidden = true;
  if (answer.stopped) status(stopped[answer.stopped]);
  else if (answer.failed ?? answer.error) status(`Mori failed: ${answer.failed ?? answer.error}`);
  else {
    problems(answer.diagnostics);
    if (answer.exit === undefined) {
      write("stderr", answer.report);
      status("Not run, because of the errors above");
    } else if (answer.exit === 0) {
      status(`Finished in ${took}`);
    } else status(`Ended with exit code ${answer.exit} after ${took}`);
  }
  const found = /in run (\d+) of (\d+) \(seed ([0-9a-f]{16})\)/.exec(written);
  if (found) {
    failing = found[3];
    $("failure").hidden = false;
    $("failure-text").textContent =
      seed === ""
        ? `Run ${found[1]} of ${found[2]} failed. Its seed, ${failing}, replays it.`
        : `Seed ${failing} failed again. Edit the program and test it with the same seed, or use every schedule.`;
    $("replay").hidden = seed !== "";
  }
}

// {1 The compiler's views}

function select(next) {
  view = next;
  for (const tab of document.querySelectorAll("[role=tab]")) {
    const chosen = tab.dataset.view === view;
    tab.setAttribute("aria-selected", chosen);
    tab.tabIndex = chosen ? 0 : -1;
    if (chosen) $("pane").setAttribute("aria-labelledby", tab.id);
  }
}

let output = [];

async function show(next) {
  const wasOutput = view === "output";
  if (wasOutput && next !== "output") output = [...$("pane").childNodes];
  select(next);
  if (next === "output") {
    if (!wasOutput) $("pane").replaceChildren(...output);
    return;
  }
  $("failure").hidden = true;
  await checking;
  if (mori.busy) return;
  const answer = await mori.ask(request(next));
  if (view !== next) return;
  $("pane").textContent = answer.text ?? answer.report ?? answer.failed ?? answer.error ?? "";
  status(answer.text === undefined ? "This program has no such view yet" : "Compiled");
}

$("run").addEventListener("click", () => run("run"));
$("test").addEventListener("click", () => run("test"));
$("stop").addEventListener("click", () => mori.stop());
$("unseed").addEventListener("click", () => {
  setSeed("");
  run(mode);
});
$("replay").addEventListener("click", () => {
  setSeed(failing);
  run(mode);
});
$("format").addEventListener("click", async () => {
  await checking;
  const answer = await mori.ask(request("format"));
  if (answer.text === undefined) problems(answer.diagnostics ?? []);
  else editor.rewrite(answer.text);
  status(answer.text === undefined ? "Not formatted, because of the errors above" : "Formatted");
});

const tabs = [...document.querySelectorAll("[role=tab]")];
for (const [i, tab] of tabs.entries()) {
  tab.addEventListener("click", () => show(tab.dataset.view));
  tab.addEventListener("keydown", ({ key }) => {
    const step = { ArrowRight: 1, ArrowLeft: -1 }[key];
    if (!step) return;
    const next = tabs[(i + step + tabs.length) % tabs.length];
    next.focus();
    show(next.dataset.view);
  });
}

addEventListener("keydown", (event) => {
  if (event.key === "Enter" && (event.ctrlKey || event.metaKey)) {
    event.preventDefault();
    run(mode);
  }
});

// {1 Links}

async function share(withSeed) {
  const { file, source, args, input } = request(mode);
  const link = await encode({ version, file, source, args, input, mode, seed: withSeed });
  history.replaceState(null, "", "/play" + link);
  try {
    await navigator.clipboard.writeText(location.href);
    status("Link copied");
  } catch {
    status("The link is in the address bar");
  }
}

$("share").addEventListener("click", () => share(seed));
$("share-run").addEventListener("click", () => share(failing));

for (const [name, { title }] of Object.entries(examples)) {
  if (title) $("example").add(new Option(title, name));
}
$("example").addEventListener("change", () => {
  const name = $("example").value;
  history.replaceState(null, "", `/play?example=${name}`);
  open(examples[name]);
});

async function restore() {
  let shared = null;
  try {
    shared = await decode(location.hash);
  } catch {
    status("This link is damaged, so here is an example instead");
  }
  if (shared) {
    $("example").selectedIndex = -1;
    open(shared);
    if (shared.version !== version) {
      status(`This link was made with Mori ${shared.version}. This is ${version}`);
    }
    return;
  }
  const asked = new URLSearchParams(location.search).get("example");
  const name = asked in examples ? asked : "counter";
  $("example").value = name;
  open(examples[name]);
}

try {
  await mori.ready;
  ({ version } = await mori.ask({ op: "version" }));
  status(`Mori ${version} is ready`);
  await restore();
  addEventListener("hashchange", restore);
} catch (error) {
  status(`Mori could not be loaded: ${error.message}`);
}
document.body.dataset.ready = "";
