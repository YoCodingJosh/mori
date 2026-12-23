// The playground's programs, read when the site is built: the front page's, from src/samples/,
// then the corpus's that need neither the network nor C.

import type { Mode } from "./mori.ts";
import { lines } from "./text.ts";

export interface Program {
  file: string;
  source: string;
  args: string[];
  input: string;
  mode: Mode;
}

export interface Example extends Program {
  title: string;
}

/** What /examples.json holds. */
export interface Examples {
  examples: Record<string, Example>;
  /** The files an `import` can read. */
  modules: Record<string, string>;
}

// Vite reads these calls without running them, so their options cannot be shared.
const files: Record<string, string> = {
  ...import.meta.glob<string>("../../../examples/**/*.{mori,args,in}", {
    query: "?raw",
    import: "default",
    eager: true,
  }),
  ...import.meta.glob<string>("../samples/*.mori", {
    query: "?raw",
    import: "default",
    eager: true,
  }),
};

const listed: [name: string, title: string, mode: Mode][] = [
  ["counter", "Counter race", "test"],
  ["counter-fixed", "Counter race, fixed", "test"],
  ["tally", "Actors: a running tally", "run"],
  ["parse", "A misspelled regex group", "run"],
  ["notes", "Capabilities: files", "run"],
  ["hello", "Hello", "run"],
  ["shapes", "Shapes", "run"],
  ["calc", "Calculator", "run"],
  ["grep-lite", "Search with a regex", "run"],
  ["json-pretty", "JSON printer", "run"],
  ["markdown-lite", "Markdown", "run"],
  ["frame-parser", "Binary frames", "run"],
  ["game-of-life", "Game of life", "run"],
  ["string-ext", "Extending String", "run"],
  ["list-props", "Property tests", "test"],
  ["todo-cli", "To-do list, with files", "run"],
  ["inventory", "Inventory, with derives", "run"],
  ["rate-limiter", "Rate limiter", "run"],
  ["kv-store", "Key-value store that crashes", "run"],
  ["job-queue", "Job queue", "run"],
  ["traffic-light", "Traffic light, with a typed hole", "run"],
  ["chat-room", "Chat room, simulated", "test"],
  ["plugin-sandbox", "Plugins with Mori.eval", "run"],
];

/** The text of a program that must be there. */
export function sourceOf(name: string) {
  const source = files[`../samples/${name}.mori`] ?? files[`../../../examples/${name}.mori`];
  if (source === undefined) throw new Error(`There is no program ${name}.mori`);
  return source;
}

export const all: Examples = {
  examples: Object.fromEntries(
    listed.map(([name, title, mode]) => {
      const beside = (extension: string) => files[`../../../examples/${name}.${extension}`] ?? "";
      const args = lines(beside("args"));
      const program = { file: `${name}.mori`, source: sourceOf(name), args, input: beside("in") };
      return [name, { title, ...program, mode }];
    }),
  ),
  modules: { "lib/inflect.mori": sourceOf("lib/inflect") },
};
