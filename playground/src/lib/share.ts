// What a link to a program carries, in the part after `#`, which browsers send to no server.

import type { Program } from "./programs.ts";

export interface Shared extends Program {
  /** The Mori that made the link. */
  version: string;
  /** The one schedule to run, or "" for them all. */
  seed: string;
}

const base64 = {
  encode: (bytes: Uint8Array) =>
    btoa(Array.from(bytes, (b) => String.fromCharCode(b)).join(""))
      .replaceAll("+", "-")
      .replaceAll("/", "_")
      .replaceAll("=", ""),
  decode: (text: string) =>
    Uint8Array.from(atob(text.replaceAll("-", "+").replaceAll("_", "/")), (c) => c.charCodeAt(0)),
};

const through = async (
  bytes: Uint8Array<ArrayBuffer>,
  stream: CompressionStream | DecompressionStream,
) =>
  new Uint8Array(await new Response(new Blob([bytes]).stream().pipeThrough(stream)).arrayBuffer());

/** The fragment that restores `state`. */
export async function encode(state: Partial<Shared>) {
  const { version, file, source, args, input, mode, seed } = state;
  const text = JSON.stringify({ version, file, source, args, input, mode, seed });
  const packed = await through(new TextEncoder().encode(text), new CompressionStream("deflate-raw"));
  return "#p=" + base64.encode(packed);
}

/** The state in `fragment`, or null when it holds none. Rejects when it is damaged. */
export async function decode(fragment: string): Promise<Shared | null> {
  if (!fragment.startsWith("#p=")) return null;
  const packed = base64.decode(fragment.slice(3));
  const bytes = await through(packed, new DecompressionStream("deflate-raw"));
  const state = JSON.parse(new TextDecoder().decode(bytes));
  const text = (value: unknown) => (typeof value === "string" ? value : "");
  return {
    version: text(state.version),
    file: text(state.file) || "main.mori",
    source: text(state.source),
    args: Array.isArray(state.args) ? state.args.map(text) : [],
    input: text(state.input),
    mode: state.mode === "test" ? "test" : "run",
    seed: /^[0-9a-f]{16}$/.test(state.seed) ? state.seed : "",
  };
}
