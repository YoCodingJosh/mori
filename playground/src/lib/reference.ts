// The standard library's reference, as `mori doc --std --json` gives it (docs/reference-json.md).

import json from "../generated/std.json";
import { encode } from "./share.ts";
import { escape } from "./text.ts";

type Kind =
  | "type"
  | "protocol"
  | "actor"
  | "function"
  | "method"
  | "message"
  | "constant"
  | "sigil"
  | "implementation";

interface Part {
  text: string;
  role: "plain" | "keyword" | "type" | "name";
  target?: { module: string; name: string };
}

interface Docs {
  html: string;
  examples: { code: string; value: string }[];
}

export interface Entry extends Docs {
  kind: Kind;
  name: string;
  anchor: string;
  signature: Part[];
  variants: string[];
  extends: string | null;
  provided: boolean;
  members: Entry[];
}

export interface Module extends Docs {
  path: string;
  docs: string;
  entries: Entry[];
}

const { version, modules: found } = json as unknown as { version: string; modules: Module[] };

// The prelude first, since every program has it.
const rank = ({ path }: Module) => (path === "std/prelude" ? 0 : 1);
export const modules = found.toSorted((a, b) => rank(a) - rank(b));

/** Whether a program has the module's names without importing it. */
export const isImplicit = ({ path }: Module) => path === "std/prelude" || path === "std/script";

/** A module's page: `/docs/std/json`. */
export const pageOf = (path: string) => `/docs/${path}`;

/** `#` and an entry's anchor, as an address has it. */
export const hash = (anchor: string) => "#" + encodeURIComponent(anchor);

export const every = (entries: Entry[]): Entry[] =>
  entries.flatMap((entry) => [entry, ...every(entry.members)]);

const addresses = new Map(
  modules.flatMap(({ path, entries }) =>
    entries
      .filter(({ kind }) => kind === "type" || kind === "protocol" || kind === "actor")
      .map(({ name, anchor }) => [`${path} ${name}`, pageOf(path) + hash(anchor)]),
  ),
);

/** A declaration in color, whose types link to their own entries. */
export const signature = (entry: Entry) =>
  entry.signature
    .map(({ text, role, target }) => {
      if (role === "name") return `<b>${escape(text)}</b>`;
      const kind = role === "keyword" || role === "type" ? role : "";
      const shown = kind ? `<span class="t-${kind}">${escape(text)}</span>` : escape(text);
      const address = target && addresses.get(`${target.module} ${target.name}`);
      return address ? `<a href="${address}">${shown}</a>` : shown;
    })
    .join("");

/** A comment's text. Its examples are shown on their own, after it. */
export const prose = ({ html }: Docs) =>
  html.replaceAll(/<pre class="examples">[^]*?<\/pre>\n/g, "").trim();

/** What a comment says first, as `mori doc` lists it. */
export function summary(docs: Docs) {
  const text = /<p>([^]*?)<\/p>/.exec(prose(docs))?.[1] ?? "";
  return (/^(?:<code>[^]*?<\/code>|[^])*?\.(?=\s|$)/.exec(text)?.[0] ?? text).replaceAll(/<\/?a\b[^>]*>/g, "");
}

const ordinals = ["first", "second", "third", "fourth"];

/** A script that prints what each of the entry's examples gives. */
export function script(module: Module, { name, examples }: Entry) {
  const uses = modules.filter(({ path }) => {
    const last = path.replace("std/", "");
    return examples.some(({ code, value }) => new RegExp(`\\b${last}\\.`).test(`${code} ${value}`));
  });
  const steps = examples.map(({ code }, i) => {
    const result = examples.length === 1 ? "result" : ordinals[i];
    if (!result) throw new Error(`${module.path} ${name} has too many examples to name`);
    return `let ${result} = ${code}\nprint("#{${result}}")\n`;
  });
  return [
    `// ${name}, from the standard library's reference.\n`,
    ...(uses.length > 0 ? [uses.map(({ path }) => `import ${path}\n`).join("")] : []),
    ...steps,
  ].join("\n");
}

/** A link that opens the entry's examples in the playground. */
export const playground = async (module: Module, entry: Entry) =>
  "/play" + (await encode({ version, file: "example.mori", source: script(module, entry), mode: "run" }));

/** A page's sections, in the order that `mori doc` has them. */
export function sections({ entries }: Module) {
  const titles: [string, Kind[]][] = [
    ["Types", ["type"]],
    ["Protocols", ["protocol"]],
    ["Actors", ["actor"]],
    ["Functions", ["function", "method"]],
    ["Constants", ["constant"]],
    ["Sigils", ["sigil"]],
    ["Implementations", ["implementation"]],
  ];
  return titles
    .map(([title, kinds]) => ({ title, entries: entries.filter(({ kind }) => kinds.includes(kind)) }))
    .filter(({ entries }) => entries.length > 0);
}

/** What /docs/std/names.json holds: each name, what it is and where. */
export type Name = [name: string, kind: string, module: string, address: string];

export const names: Name[] = modules.flatMap(({ path, entries }) =>
  every(entries).flatMap(({ name, kind, anchor, variants }): Name[] => {
    const address = pageOf(path) + hash(anchor);
    return [
      [name, kind, path, address],
      ...variants.map((variant): Name => [`${name}.${variant}`, "constructor", path, address]),
    ];
  }),
);
