// The page's side of the playground: asks Mori in a worker, and stops programs that run too long
// or print too much.

const TIMEOUT_MS = 10_000;

export class Mori {
  #worker;
  #ready;
  #current = null;

  constructor() {
    this.#start();
  }

  #start() {
    const worker = new Worker(new URL("worker.js", import.meta.url));
    this.#worker = worker;
    this.#ready = new Promise((resolve, reject) => {
      worker.onerror = (event) => {
        reject(new Error(event.message || "Mori could not be loaded"));
        this.#end({ failed: event.message || "Mori could not be loaded" });
      };
      worker.onmessage = ({ data }) => {
        if (data.type === "ready") resolve();
        else if (data.type === "output") this.#current?.onOutput(data.stream, data.text);
        else if (data.type === "limit") this.#restart({ stopped: "limit" });
        else if (data.type === "failed") this.#restart({ failed: data.message });
        else this.#end(data.answer);
      };
    });
    // Whoever asks next sees the failure; no one may be asking yet.
    this.#ready.catch(() => {});
  }

  #end(result) {
    const current = this.#current;
    this.#current = null;
    clearTimeout(current?.timer);
    current?.resolve(result);
  }

  // A worker busy with a program hears nothing, so only ending it stops the program.
  #restart(result) {
    this.#worker.terminate();
    this.#start();
    this.#end(result);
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
   * Sends `request` (README.md lists the kinds) and gives its answer, or `{stopped: "user" |
   * "timeout" | "limit"}`, or `{failed: message}`. A program's output goes to `onOutput(stream,
   * text)` as it is written. One request runs at a time: a new one stops the last.
   */
  async ask(request, { onOutput = () => {}, timeout = TIMEOUT_MS } = {}) {
    if (this.busy) this.stop();
    const answer = new Promise((resolve) => {
      this.#current = { resolve, onOutput, timer: undefined };
    });
    const mine = this.#current;
    try {
      await this.#ready;
    } catch (error) {
      if (this.#current === mine) this.#end({ failed: error.message });
      return answer;
    }
    // Stopped, or replaced, while Mori was still loading.
    if (this.#current !== mine) return answer;
    mine.timer = setTimeout(() => this.#restart({ stopped: "timeout" }), timeout);
    this.#worker.postMessage(request);
    return answer;
  }

  /** Stops the running request, if there is one. */
  stop() {
    if (this.busy) this.#restart({ stopped: "user" });
  }
}
