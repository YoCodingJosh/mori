// Runs Mori off the page's thread, since checking a program can run code as well as running it
// can (D0142). It answers one request at a time and cannot be interrupted, so the page stops a
// program by ending this worker (mori.ts), which is why output goes out as it is written.
//
// main.bc.wasm.js is not a module, so this is a classic worker, with no `import` or `export`.

type FromWorker = import("./mori.ts").FromWorker;
type Stream = import("./mori.ts").Stream;

/** What main.ml defines. */
declare const moriHandle: (request: string) => string;
declare function importScripts(...urls: string[]): void;

const OUTPUT_LIMIT = 1_000_000;

const streams: Record<1 | 2, { name: Stream; decoder: TextDecoder }> = {
  1: { name: "stdout", decoder: new TextDecoder() },
  2: { name: "stderr", decoder: new TextDecoder() },
};
let written = 0;

const post = (message: FromWorker) => postMessage(message);

/** main.ml calls this with each piece a program writes, a character for each byte. */
function moriWrite(stream: 1 | 2, bytes: string) {
  if (written > OUTPUT_LIMIT) return;
  written += bytes.length;
  const { name, decoder } = streams[stream];
  const chunk = Uint8Array.from(bytes, (c) => c.charCodeAt(0));
  const text = decoder.decode(chunk, { stream: true });
  if (text !== "") post({ type: "output", stream: name, text });
  if (written > OUTPUT_LIMIT) post({ type: "limit" });
}

/** main.ml calls this once it can answer. */
const moriReady = () => post({ type: "ready" });

onmessage = ({ data }: MessageEvent<import("./mori.ts").Request>) => {
  written = 0;
  try {
    const answer = JSON.parse(moriHandle(JSON.stringify(data)));
    post({ type: "answer", answer });
  } catch (error) {
    const message =
      error instanceof RangeError ? "the program ran out of stack or memory" : String(error);
    post({ type: "failed", message });
  }
};

// The loader starts Mori in a promise, whose failure does not reach the page's `onerror` by itself.
addEventListener("unhandledrejection", ({ reason }) => {
  post({ type: "broken", message: reason instanceof Error ? reason.message : String(reason) });
});

// wasm_of_ocaml's loader looks for its files beside the script a page is running, which a worker
// does not know, or else beside the worker.
const loader = new URL("/mori/main.bc.wasm.js", location.href).href;
Object.assign(globalThis, { moriWrite, moriReady, document: { currentScript: { src: loader } } });
importScripts(loader);
