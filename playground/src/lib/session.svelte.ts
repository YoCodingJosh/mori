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
import { lines, positions } from "./text.ts";

export type View = "output" | CompilerView;

interface Piece {
  stream: Stream;
  text: string;
}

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

  // The result
  view = $state<View>("output");
  output = $state<Piece[]>([]);
  compiled = $state("");
  running = $state(false);
  status = $state("Loading Mori");
  failure = $state<{ run: number; runs: number; seed: string; replayed: boolean } | null>(null);
  usesEval = $state(false);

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
  /** The check under way, which a run waits for, since asking for one stops the other. */
  #checking: Promise<void> = Promise.resolve();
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
      this.status = `Mori ${this.#version} is ready`;
      await this.restore();
    } catch (error) {
      this.status = `Mori could not be loaded: ${(error as Error).message}`;
    }
  }

  get #fileName() {
    return this.file.trim() || "main.mori";
  }

  #request(op: Request["op"]): Request {
    const { source, input, seed } = this;
    const args = lines(this.args);
    return { op, file: this.#fileName, source, args, input, seed, modules: this.#modules };
  }

  // {1 Opening a program}

  #open(program: Program & { seed?: string }) {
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
    this.view = "output";
    this.check();
  }

  #openExample(name: string) {
    const example = this.examples[name];
    if (!example) return;
    this.example = name;
    this.#open(example);
  }

  /** Opens the example the reader picked. */
  pick(name: string) {
    history.replaceState(null, "", `/play?example=${name}`);
    this.#openExample(name);
  }

  /** Opens what the page's address holds. */
  async restore() {
    let shared: Shared | null = null;
    try {
      shared = await decode(location.hash);
    } catch {
      this.status = "This link is damaged, so here is an example instead";
    }
    if (shared) {
      this.example = "";
      this.#open(shared);
      if (shared.version !== this.#version) {
        this.status = `This link was made with Mori ${shared.version}. This is ${this.#version}`;
      }
      return;
    }
    const asked = new URLSearchParams(location.search).get("example") ?? "";
    this.#openExample(Object.hasOwn(this.examples, asked) ? asked : "counter");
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

  check() {
    clearTimeout(this.#checkSoon);
    // A running program is not worth stopping for this. Its answer has what a check gives.
    if (this.mori.busy) return this.#checking;
    const request = this.#request("check");
    this.#checking = this.mori
      .ask(request, { timeout: 3000 })
      .then((answer) => this.#found(request, answer));
    return this.#checking;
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
    await this.#checking;
    const request = this.#request("format");
    const answer = await this.mori.ask(request);
    this.#found(request, answer);
    if (answer.text !== undefined) this.rewrite(answer.text);
    this.status =
      answer.text === undefined ? "Not formatted, because of the errors above" : "Formatted";
  }

  // {1 Running}

  async run(mode: Mode = this.mode) {
    const turn = ++this.#turn;
    this.mode = mode;
    this.view = "output";
    this.output = [];
    this.failure = null;
    this.running = true;
    await this.#checking;
    if (turn !== this.#turn) return;
    this.usesEval = /\bMori\.eval\b/.test(this.source);
    this.status = mode === "test" ? "Testing" : "Running";

    let printed = "";
    let waiting: Piece[] = [];
    const draw = () => {
      if (turn === this.#turn) this.output.push(...waiting);
      waiting = [];
    };
    const drawing = setInterval(draw, DRAW_MS);
    const request = this.#request(mode);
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
    if (turn !== this.#turn) return;

    this.running = false;
    this.#found(request, answer);
    if (answer.report && answer.exit === undefined) {
      this.output.push({ stream: "stderr", text: answer.report });
    }
    const failure = failingRun(printed);
    this.failure = failure && { ...failure, replayed: request.seed !== "" };
    this.status = ending(answer, took);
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
    await this.#checking;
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
  async share(seed = this.seed) {
    const { file, source, args, input } = this.#request(this.mode) as Required<Request>;
    const link = await encode({
      version: this.#version,
      file,
      source,
      args,
      input,
      mode: this.mode,
      seed,
    });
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
  if (answer.exit === 0) return `Finished in ${took}`;
  return `Ended with exit code ${answer.exit} after ${took}`;
}
