// What the playground holds, and what its buttons do. The components show it.

import {
  type Answer,
  type CompilerView,
  type Diagnostic,
  type Fix,
  failingRun,
  type Mode,
  Mori,
  type Request,
  type Stream,
} from "./mori.ts";
import type { Example, Examples, Program } from "./programs.ts";
import { decode, encode, type Shared } from "./share.ts";
import { lines, offsetOf, positions } from "./text.ts";

export type View = "output" | CompilerView;

interface Piece {
  stream: Stream;
  text: string;
}

type Draft = Program & { seed?: string };
type Failure = NonNullable<ReturnType<typeof failingRun>> & {
  replayed: boolean;
  program: Program & { seed: string };
};

const stopped = {
  user: "Stopped",
  timeout: "Stopped after 10 seconds",
  limit: "Stopped after printing 1 MB",
};

/** How often to draw output. A program can write far faster than a page can. */
const DRAW_MS = 30;

export class Session {
  // The program
  file = $state("main.mori");
  source = $state("");
  args = $state("");
  input = $state("");
  inputsOpen = $state(false);
  /** What the program is for: its button stands out, and a link keeps it. */
  mode = $state<Mode>("run");
  /** The one schedule to run, or "" for them all. */
  seed = $state("");

  // The list of examples, and the name of the one that was opened
  examples = $state.raw<Record<string, Example>>({});
  example = $state("");
  /** A link opens its own entry in the picker, alongside the built-in examples. */
  shared = $state.raw<(Shared & { hash: string }) | null>(null);
  original = $derived(this.example ? this.examples[this.example] : this.shared);
  modified = $derived.by(() => {
    const program = this.original;
    if (!program) return false;
    return (
      this.file !== program.file ||
      this.source !== program.source ||
      this.args !== program.args.join("\n") ||
      this.input !== program.input
    );
  });
  #drafts = new Map<string, Draft>();

  // The result
  view = $state<View>("output");
  output = $state<Piece[]>([]);
  compiled = $state("");
  running = $state(false);
  status = $state("Loading Mori");
  failure = $state.raw<Failure | null>(null);
  usesEval = $state(false);
  /** The program whose output is shown, as it was when it started. */
  #ran = $state.raw<ReturnType<Session["program"]> | null>(null);
  /** Whether the output is of another program than the one that would run now. */
  outdated = $derived.by(() => {
    if (!this.#ran) return false;
    return JSON.stringify(this.#ran) !== JSON.stringify(this.program());
  });

  /** What the last check found, and the text it was about. */
  #checked = $state.raw<{ source: string; diagnostics: Diagnostic[] }>({
    source: "",
    diagnostics: [],
  });
  diagnostics = $derived(this.#checked.diagnostics);
  stale = $derived(this.#checked.source !== this.source);
  marks = $derived.by(() => {
    if (this.stale) return [];
    const at = positions(this.source);
    return this.diagnostics
      .filter((d) => d.file === this.#fileName)
      .map((d) => ({
        start: at(d.span.start.offset),
        end: at(d.span.end.offset),
        severity: d.severity,
      }));
  });

  /** Replaces the text in the editor, so that it can be undone. */
  rewrite: (text: string) => void = (text) => (this.source = text);

  mori!: Mori;
  #modules: Record<string, string> = {};
  #version = "";
  /** The last short request, which others wait for, since asking for one stops the other. */
  #brief: Promise<unknown> = Promise.resolve();
  #questions = { complete: 0, hover: 0 };
  #checkSoon: ReturnType<typeof setTimeout> | undefined;
  /** Counts runs, so that one that was replaced says nothing more. */
  #turn = 0;

  async start() {
    this.mori = new Mori();
    try {
      const response = await fetch("/examples.json");
      const { examples, modules }: Examples = await response.json();
      this.examples = examples;
      this.#modules = modules;
      await this.mori.ready;
      this.#version = (await this.mori.ask({ op: "version" })).version ?? "";
      await this.restore();
    } catch (error) {
      this.status = `Mori could not be loaded: ${(error as Error).message}`;
    }
  }

  get #fileName() {
    return this.file.trim() || "main.mori";
  }

  /** The program that would run now. */
  program() {
    const { source, input, seed, mode } = this;
    return { file: this.#fileName, source, args: lines(this.args), input, seed, mode };
  }

  #request(op: Request["op"], program = this.program()): Request {
    const { file, source, args, input, seed } = program;
    return { op, file, source, args, input, seed, modules: this.#modules };
  }

  // {1 Opening a program}

  #open(name: string) {
    this.example = name;
    const program: Draft | null | undefined = this.#drafts.get(name) ?? this.original;
    if (!program) return;
    this.#turn++;
    this.mori.stop();
    this.running = false;
    this.source = program.source;
    this.file = program.file;
    this.args = program.args.join("\n");
    this.input = program.input;
    this.inputsOpen = program.args.length > 0 || program.input !== "";
    this.mode = program.mode;
    this.seed = program.seed ?? "";
    this.failure = null;
    this.output = [];
    this.#ran = null;
    this.usesEval = false;
    this.view = "output";
    this.status = !name && this.shared && this.shared.version !== this.#version
      ? `This link was made with Mori ${this.shared.version}. This is ${this.#version}`
      : `Mori ${this.#version} is ready`;
    this.check();
  }

  #remember() {
    if (!this.modified) {
      this.#drafts.delete(this.example);
      return;
    }
    // Preserve the fields as typed, even an unfinished file name or a trailing newline.
    const { file, source, args, input, mode, seed } = this;
    this.#drafts.set(this.example, {
      file,
      source,
      args: args === "" ? [] : args.split("\n"),
      input,
      mode,
      seed,
    });
  }

  /** Opens the example the reader picked, or the draft they left here. */
  pick(name: string, reset = false) {
    if (reset) this.#drafts.delete(name);
    else this.#remember();
    const path = name ? `/play?example=${name}` : `/play${this.shared?.hash ?? ""}`;
    history.replaceState(null, "", path);
    this.#open(name);
  }

  /** Opens what the page's address holds. */
  async restore() {
    let shared: Shared | null = null;
    let damaged = false;
    try {
      shared = await decode(location.hash);
    } catch {
      damaged = true;
    }
    this.#remember();
    if (shared) {
      this.shared = { ...shared, hash: location.hash };
      this.#drafts.delete("");
      this.#open("");
      return;
    }
    const asked = new URLSearchParams(location.search).get("example") ?? "";
    this.#open(Object.hasOwn(this.examples, asked) ? asked : "counter");
    if (damaged) this.status = "This link is damaged, so here is an example instead";
  }

  // {1 Checking}

  /** Checks again once the reader pauses. */
  edited() {
    clearTimeout(this.#checkSoon);
    this.#checkSoon = setTimeout(async () => {
      await this.check();
      if (this.view !== "output") this.show(this.view);
    }, 350);
  }

  async check() {
    clearTimeout(this.#checkSoon);
    const request = this.#request("check");
    // A running program's answer has what a check gives.
    const answer = await this.#briefly(request);
    if (answer) this.#found(request, answer);
  }

  /**
   * Asks for something short once the last such answer is in, if it is still `wanted` then. A
   * running program is not worth stopping for one, so meanwhile the answer is `null`.
   */
  #briefly(request: Request, wanted = () => true) {
    const answer = this.#brief.then(() =>
      this.running || this.mori.busy || !wanted() ? null : this.mori.ask(request, { timeout: 3000 }),
    );
    this.#brief = answer;
    return answer;
  }

  /** Asks about the place `at` in `source`. A newer question of its kind replaces one that waits. */
  #question(op: "complete" | "hover", source: string, at: number) {
    const mine = ++this.#questions[op];
    const request = { ...this.#request(op), source, offset: offsetOf(source, at) };
    return this.#briefly(request, () => mine === this.#questions[op]);
  }

  /** What could be written at `at` in `source`, and where the name it completes starts. */
  async complete(source: string, at: number) {
    const answer = await this.#question("complete", source, at);
    if (!answer?.items || answer.start === undefined) return null;
    return { start: positions(source)(answer.start), items: answer.items };
  }

  /** The declaration and docs of the name at `at` in `source`, or the type of the code there. */
  async explain(source: string, at: number) {
    const answer = await this.#question("hover", source, at);
    if (answer?.code === undefined) return null;
    const { code, docs = "", start = 0, end = 0 } = answer;
    const position = positions(source);
    return { code, docs, start: position(start), end: position(end) };
  }

  #found({ source = "" }: Request, { diagnostics }: Answer) {
    if (diagnostics && this.source === source) this.#checked = { source, diagnostics };
  }

  /** The string position where `problem` starts in the text it was found in. */
  startOf(problem: Diagnostic) {
    return positions(this.#checked.source)(problem.span.start.offset);
  }

  apply(fix: Fix) {
    if (this.stale) return;
    const at = positions(this.source);
    // Every edit is to the text as it was checked, so the last goes first.
    const edits = fix.edits.toSorted((a, b) => b.span.start.offset - a.span.start.offset);
    let text = this.source;
    for (const { span, replacement } of edits) {
      text = text.slice(0, at(span.start.offset)) + replacement + text.slice(at(span.end.offset));
    }
    this.rewrite(text);
  }

  async format() {
    const turn = this.#turn;
    await this.#brief;
    if (turn !== this.#turn) return;
    const request = this.#request("format");
    const answer = await this.mori.ask(request);
    if (turn !== this.#turn || request.source !== this.source) return;
    if (answer.text === undefined) {
      this.#found(request, answer);
      this.status = "Not formatted, because of the errors above";
      return;
    }
    // The formatter only checks syntax. Keep type errors until the editor rechecks a change.
    this.rewrite(answer.text);
    this.status = "Formatted";
  }

  // {1 Running}

  async run(mode: Mode = this.mode) {
    const turn = ++this.#turn;
    this.mode = mode;
    this.view = "output";
    this.output = [];
    this.#ran = null;
    this.failure = null;
    this.running = true;
    await this.#brief;
    if (turn !== this.#turn) return false;
    this.usesEval = /\bMori\.eval\b/.test(this.source);
    this.status = mode === "test" ? "Testing" : "Running";

    let printed = "";
    let waiting: Piece[] = [];
    const draw = () => {
      if (turn === this.#turn) this.output.push(...waiting);
      waiting = [];
    };
    const drawing = setInterval(draw, DRAW_MS);
    // Edits made during or after the run must not change a link to its failing schedule.
    const program = this.program();
    this.#ran = program;
    const request = this.#request(mode, program);
    const began = performance.now();
    const answer = await this.mori.ask(request, {
      onOutput: (stream, text) => {
        printed += text;
        const last = waiting.at(-1);
        if (last?.stream === stream) last.text += text;
        else waiting.push({ stream, text });
      },
    });
    const took = `${Math.max(1, Math.round(performance.now() - began))} ms`;
    clearInterval(drawing);
    draw();
    if (turn !== this.#turn) return false;

    this.running = false;
    this.#found(request, answer);
    if (answer.report && answer.exit === undefined) {
      this.output.push({ stream: "stderr", text: answer.report });
    }
    const failure = failingRun(printed);
    this.failure = failure && {
      ...failure,
      replayed: program.seed !== "",
      program: { ...program, seed: failure.seed },
    };
    this.status = ending(answer, took);
    return true;
  }

  stop() {
    this.mori.stop();
  }

  /** Runs only the schedule that failed. */
  replay() {
    if (this.failure) this.seed = this.failure.seed;
    return this.run();
  }

  /** Runs every schedule again. */
  unseed() {
    this.seed = "";
    return this.run();
  }

  // {1 The compiler's views}

  async show(view: View) {
    this.view = view;
    if (view === "output") return;
    await this.#brief;
    if (this.mori.busy) {
      this.compiled = "";
      return;
    }
    const answer = await this.mori.ask(this.#request(view));
    if (this.view !== view) return;
    this.compiled = answer.text ?? answer.report ?? answer.failed ?? answer.error ?? "";
    this.status = answer.text === undefined ? "This program has no such view yet" : "Compiled";
  }

  // {1 Links}

  /** Puts a link to the program in the address bar and on the clipboard. */
  async share(program = this.program()) {
    const link = await encode({ ...program, version: this.#version });
    history.replaceState(null, "", "/play" + link);
    try {
      await navigator.clipboard.writeText(location.href);
      this.status = "Link copied";
    } catch {
      this.status = "The link is in the address bar";
    }
  }
}

/** What to say when a program ends. */
function ending(answer: Answer, took: string) {
  if (answer.stopped) return stopped[answer.stopped];
  const broken = answer.failed ?? answer.error;
  if (broken !== undefined) return `Mori failed: ${broken}`;
  if (answer.exit === undefined) return "Not run, because of the errors above";
  if (answer.idleTests !== undefined) {
    return answer.idleTests > 0
      ? "Not run. Choose Test to run this file’s tests."
      : "Not run. Add a top-level statement or a main function.";
  }
  if (answer.exit === 0) return `Finished in ${took}`;
  return `Ended with exit code ${answer.exit} after ${took}`;
}
