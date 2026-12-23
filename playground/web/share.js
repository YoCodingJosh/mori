// What a link to a program carries, in the part after `#`, which browsers send to no server.

const base64 = {
  encode: (bytes) =>
    btoa(Array.from(bytes, (b) => String.fromCharCode(b)).join(""))
      .replaceAll("+", "-")
      .replaceAll("/", "_")
      .replaceAll("=", ""),
  decode: (text) =>
    Uint8Array.from(atob(text.replaceAll("-", "+").replaceAll("_", "/")), (c) => c.charCodeAt(0)),
};

const through = async (bytes, stream) =>
  new Uint8Array(await new Response(new Blob([bytes]).stream().pipeThrough(stream)).arrayBuffer());

/** The fragment that restores `state`: the version, file, source, args, input, mode and seed. */
export async function encode(state) {
  const { version, file, source, args, input, mode, seed } = state;
  const text = JSON.stringify({ version, file, source, args, input, mode, seed });
  const packed = await through(new TextEncoder().encode(text), new CompressionStream("deflate-raw"));
  return "#p=" + base64.encode(packed);
}

/** The state in `fragment`, or null when it holds none. Rejects when it is damaged. */
export async function decode(fragment) {
  if (!fragment.startsWith("#p=")) return null;
  const packed = base64.decode(fragment.slice(3));
  const bytes = await through(packed, new DecompressionStream("deflate-raw"));
  const state = JSON.parse(new TextDecoder().decode(bytes));
  const text = (value) => (typeof value === "string" ? value : "");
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
