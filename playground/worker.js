// Runs Mori off the page's thread, since checking a program can run code as well as running it
// can (D0142). It answers one request at a time and cannot be interrupted, so the page stops a
// program by ending this worker (client.js), which is why output goes out as it is written.
//
// To the page: {type: "ready"}, then for each request any number of
// {type: "output", stream: "stdout" | "stderr", text}, maybe {type: "limit"}, then
// {type: "answer", answer} or {type: "failed", message}.

const OUTPUT_LIMIT = 1_000_000;

const streams = {
  1: { name: "stdout", decoder: new TextDecoder() },
  2: { name: "stderr", decoder: new TextDecoder() },
};
let written = 0;

globalThis.moriWrite = (stream, bytes) => {
  if (written > OUTPUT_LIMIT) return;
  written += bytes.length;
  const { name, decoder } = streams[stream];
  const chunk = Uint8Array.from(bytes, (c) => c.charCodeAt(0));
  const text = decoder.decode(chunk, { stream: true });
  if (text !== "") postMessage({ type: "output", stream: name, text });
  if (written > OUTPUT_LIMIT) postMessage({ type: "limit" });
};

globalThis.moriReady = () => postMessage({ type: "ready" });

onmessage = ({ data }) => {
  written = 0;
  try {
    const answer = JSON.parse(moriHandle(JSON.stringify(data)));
    postMessage({ type: "answer", answer });
  } catch (error) {
    const message =
      error instanceof RangeError ? "the program ran out of stack or memory" : String(error);
    postMessage({ type: "failed", message });
  }
};

importScripts("main.bc.wasm.js");
