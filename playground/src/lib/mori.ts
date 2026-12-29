// The page's side of Mori: asks it in a worker, and stops programs that run too long or print
// too much. README.md describes the requests and answers.

export type Stream = "stdout" | "stderr";
export type Mode = "run" | "test";
export type CompilerView = "core" | "nir" | "c";

export interface Request {
  op: Mode | CompilerView | "check" | "format" | "version" | "complete" | "hover";
  file?: string;
  source?: string;
  args?: string[];
  input?: string;
  seed?: string;
  modules?: Record<string, string>;
  /** Where in `source` a question is about, in bytes. */
  offset?: number;
}

/** Something that could be written where the cursor is. */
export interface Completion {
  text: string;
  /** Its type or declaration. */
  detail: string;
  docs: string;
  /** Whether it is a method whose only call is `()`. */
  calls?: true;
}

interface Position {
  offset: number;
  line: number;
}

/** A place in a file. Its offsets count bytes: `positions` gives a string's. */
export interface Span {
  start: Position;
  end: Position;
}

export interface Fix {
  title: string;
  edits: { file: string; span: Span; replacement: string }[];
}

/** The part the site uses of what docs/diagnostics.md describes. */
export interface Diagnostic {
  code: string;
  page: string;
  severity: "error" | "warning" | "hole";
  file: string;
  span: Span;
  message: string;
  label: string | null;
  notes: string[];
  details: { heading: string; text: string }[];
  fixes: Fix[];
}

export interface Answer {
  diagnostics?: Diagnostic[];
  report?: string;
  text?: string;
  exit?: number;
  /** Number of tests when Run found neither statements nor a main function. */
  idleTests?: number;
  version?: string;
  /** What `complete` found, to replace the text from `start` to the cursor. */
  items?: Completion[];
  /** What `hover` found: `code` and its `docs`, about the text from `start` to `end`. */
  code?: string;
  docs?: string;
  start?: number;
  end?: number;
  stopped?: "user" | "timeout" | "limit";
  error?: string;
  failed?: string;
}

export type FromWorker =
  | { type: "ready" }
  | { type: "output"; stream: Stream; text: string }
  | { type: "limit" }
  | { type: "answer"; answer: Answer }
  | { type: "failed"; message: string }
  /** The worker itself cannot go on, as when Mori did not load. */
  | { type: "broken"; message: string };

type OnOutput = (stream: Stream, text: string) => void;

interface Asked {
  resolve: (answer: Answer) => void;
  onOutput: OnOutput;
  timer?: ReturnType<typeof setTimeout>;
}

const TIMEOUT_MS = 10_000;

export class Mori {
  #worker!: Worker;
  #ready!: Promise<void>;
  #settleReady!: (next: Promise<void>) => void;
  #current: Asked | null = null;

  constructor() {
    this.#start();
  }

  #start() {
    const worker = new Worker(new URL("./worker.ts", import.meta.url));
    this.#worker = worker;
    this.#ready = new Promise((resolve, reject) => {
      this.#settleReady = resolve;
      const broken = (message: string) => {
        reject(new Error(message));
        this.#end({ failed: message });
      };
      worker.onerror = (event) => broken(event.message || "Mori could not be loaded");
      worker.onmessage = ({ data }: MessageEvent<FromWorker>) => {
        switch (data.type) {
          case "ready":
            return resolve();
          case "output":
            return this.#current?.onOutput(data.stream, data.text);
          case "limit":
            return this.#restart({ stopped: "limit" });
          case "broken":
            return broken(data.message);
          case "failed":
            return this.#restart({ failed: data.message });
          case "answer":
            return this.#end(data.answer);
        }
      };
    });
    // Whoever asks next sees the failure; no one may be asking yet.
    this.#ready.catch(() => {});
  }

  #end(answer: Answer) {
    const current = this.#current;
    this.#current = null;
    clearTimeout(current?.timer);
    current?.resolve(answer);
  }

  // A worker busy with a program hears nothing, so only ending it stops the program.
  #restart(answer: Answer) {
    this.#worker.terminate();
    // A worker ended while it loads never says it is ready, so who waits for it waits for the next.
    const settle = this.#settleReady;
    this.#start();
    settle(this.#ready);
    this.#end(answer);
  }

  /** Whether Mori has loaded: rejects when it cannot. */
  get ready() {
    return this.#ready;
  }

  /** Whether a request is running. */
  get busy() {
    return this.#current !== null;
  }

  /**
   * Sends `request` and gives its answer. A program's output goes to `onOutput` as it is
   * written. One request runs at a time: a new one stops the last.
   */
  ask(
    request: Request,
    { onOutput = () => {}, timeout = TIMEOUT_MS }: { onOutput?: OnOutput; timeout?: number } = {},
  ): Promise<Answer> {
    if (this.busy) this.stop();
    const { promise, resolve } = Promise.withResolvers<Answer>();
    const mine: Asked = { resolve, onOutput };
    this.#current = mine;
    // Not awaited: one that is stopped while Mori loads has its answer at once.
    this.#ready.then(
      () => {
        // Stopped, or replaced, while Mori was still loading.
        if (this.#current !== mine) return;
        mine.timer = setTimeout(() => this.#restart({ stopped: "timeout" }), timeout);
        this.#worker.postMessage(request);
      },
      (error: Error) => {
        if (this.#current === mine) this.#end({ failed: error.message });
      },
    );
    return promise;
  }

  /** Stops the running request, if there is one. */
  stop() {
    if (this.busy) this.#restart({ stopped: "user" });
  }
}

/** The failure of a simulated test in what `mori test` printed. */
export function failingRun(printed: string) {
  const found = /in run (\d+) of (\d+) \(seed ([0-9a-f]{16})\)/.exec(printed);
  if (!found) return null;
  const [, run, runs, seed] = found as unknown as [string, string, string, string];
  return { run: Number(run), runs: Number(runs), seed };
}
