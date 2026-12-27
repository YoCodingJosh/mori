// The tree that tree-sitter gives, written as `mori parse` writes the compiler's (ast_dump.ml), so
// that a test can say whether both read a program the same way.

import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";

/** A string's text, which only the compiler reads: its escapes and its indentation. */
const TEXT = Symbol("text");

const unescape = (xml) =>
  xml.replace(/&(lt|gt|amp|quot|apos);/g, (_, name) => ({ lt: "<", gt: ">", amp: "&", quot: '"', apos: "'" })[name]);

/** Reads `tree-sitter parse --xml` into nodes `{ type, field, text, children, tokens }`, one a file. */
function readXml(xml) {
  const files = [];
  const stack = [];
  for (const [, close, type, attributes, text] of xml.matchAll(/<(\/?)([\w?]+)([^>]*)>|([^<]+)/g)) {
    const top = stack.at(-1);
    if (text !== undefined) {
      // A token without a name is on a line of its own, in the tree's order among its siblings.
      if (top && top.type !== "source")
        for (const token of text.split("\n").map((line) => line.trim()))
          if (token !== "") top.children.push({ token: unescape(token) });
    } else if (close) {
      stack.pop();
    } else if (type !== "?xml" && type !== "sources") {
      const value = (name) => attributes.match(new RegExp(` ?\\b${name}="([^"]*)"`))?.[1];
      const node = { type, field: value("field"), children: [] };
      if (type === "source") files.push(node);
      else {
        node.span = ["srow", "scol", "erow", "ecol"].map((name) => Number(value(name)));
        top.children.push(node);
      }
      if (!attributes.endsWith("/")) stack.push(node);
    }
  }
  return files.map((file) => file.children[0]);
}

/** The trees of the files at `paths`, with the text of each node. */
export function trees(paths, cwd) {
  // It fails when a file has a mistake, which its tree shows too.
  const { stdout } = spawnSync("tree-sitter", ["parse", "--xml", ...paths], {
    cwd,
    encoding: "utf8",
    maxBuffer: 1 << 30,
  });
  const roots = readXml(stdout);
  if (roots.length !== paths.length) throw new Error(`${roots.length} trees for ${paths.length} files`);
  roots.forEach((root, i) => {
    // Columns count bytes.
    const lines = readFileSync(paths[i]).toString("latin1").split("\n");
    const add = (node) => {
      if (!node.span) return;
      const [srow, scol, erow, ecol] = node.span;
      node.text =
        srow === erow
          ? lines[srow].slice(scol, ecol)
          : [lines[srow].slice(scol), ...lines.slice(srow + 1, erow), lines[erow].slice(0, ecol)].join("\n");
      node.children = node.children.filter((child) => !/^(doc_)?comment$/.test(child.type ?? ""));
      node.children.forEach(add);
    };
    add(root);
  });
  return roots;
}

const named = (node) => node.children.filter((child) => child.type);
const field = (node, name) => node.children.find((child) => child.field === name);
const has = (node, token) => node.children.some((child) => child.token === token);
const tokens = (node) => node.children.filter((child) => child.token).map((child) => child.token);
const maybe = (node, f) => (node ? [f(node)] : []);
const digits = (node) => node.text.replaceAll("_", "");
const qualified = (node) => named(node).slice(0, field(node, "module") ? 2 : 1).map((n) => n.text).join(".");

/** What each kind of node is in the compiler's tree: an atom, or a list. */
const shapes = {
  // Expressions and patterns.
  identifier: (n) => n.text,
  self: () => "self",
  todo: () => "todo",
  true: () => "true",
  false: () => "false",
  wildcard: () => "_",
  integer: digits,
  float: digits,
  decimal: digits,
  duration: digits,
  negative: (n) => "-" + digits(named(n)[0]),
  regex: (n) => n.text,
  raw_string: () => ["join", "r", TEXT],
  sigil: (n) => ["join", field(n, "name").text, TEXT],
  string: (n) => string(n, "str", TEXT),
  triple_string: (n) => string(n, "triple-str", ["triple", TEXT]),
  constructor: qualified,
  unit: () => "()",
  parenthesized_expression: (n) => ["paren", ...all(n)],
  tuple: (n) => ["tuple", ...all(n)],
  list: (n) => ["list", ...all(n)],
  map: (n) => ["map", ...all(n)],
  map_entry: (n) => ["=>", ...all(n)],
  record_expression: (n) => [
    "record",
    ...maybe(field(n, "type"), shape),
    ...maybe(field(n, "base"), (base) => ["..", shape(base)]),
    ...named(n).filter((c) => c.type === "field_value").map(shape),
  ],
  field_value: all,
  binary: (n) => ["bits", ...all(n)],
  segment: all,
  spawn_expression: (n) => ["spawn", shape(field(n, "actor")), ...all(field(n, "arguments"))],
  unsafe_expression: (n) => ["unsafe", ...all(field(n, "body"))],
  labeled_argument: (n) => [field(n, "label").text + ":", shape(field(n, "value"))],
  binary_expression: (n) => [tokens(n)[0], ...all(n)],
  unary_expression: (n) => [has(n, "-") ? "neg" : "!", ...all(n)],
  message_expression: (n) => [tokens(n)[0], ...all(n)],
  within_expression: (n) => ["within", ...all(n)],
  try_expression: (n) => ["?", ...all(n)],
  index_expression: (n) => ["index", ...all(n)],
  field_expression: (n) => [tokens(n)[0], ...all(n)],
  call_expression: (n) => {
    const args = field(n, "arguments");
    const callee = shape(field(n, "function"));
    if (!args) return ["call-block", callee, shape(field(n, "trailing"))];
    return ["call", callee, ...all(args), ...maybe(field(n, "trailing"), (b) => ["trailing", shape(b)])];
  },
  block: (n) => ["block", ...all(n)],
  block_parameters: (n) => ["params", ...all(n)],
  if_expression: (n) => [
    "if",
    shape(field(n, "condition")),
    ["then", ...all(field(n, "then"))],
    ...maybe(field(n, "else"), (e) => ["else", ...(e.type === "body" ? all(e) : [shape(e)])]),
  ],
  let_condition: (n) => ["let", ...all(n)],
  match_expression: (n) => ["match", ...all(n)],
  arm: (n) => {
    const result = field(n, "result");
    return ["arm", shape(field(n, "pattern")), result.type === "body" ? ["do", ...all(result)] : shape(result)];
  },
  constructor_pattern: (n) => {
    const name = qualified(n);
    const args = named(n).slice(field(n, "module") ? 2 : 1);
    return has(n, "(") ? [name, ...args.map(shape)] : name;
  },
  tuple_pattern: (n) => ["tuple", ...all(n)],
  binary_pattern: (n) => ["bits", ...all(n)],
  segment_pattern: (n) => [
    shape(field(n, "value")),
    ...maybe(field(n, "kind"), (kind) => {
      const size = field(n, "size");
      return size ? [kind.text, shape(size)] : kind.text;
    }),
  ],

  // Statements.
  let_statement: (n) => [
    "let",
    ...named(n).filter((c) => c.field !== "else").map(shape),
    ...maybe(field(n, "else"), (b) => ["else", ...all(b)]),
  ],
  var_statement: (n) => ["var", ...all(n)],
  assignment: (n) => [tokens(n)[0], ...all(n)],
  for_statement: (n) => [
    has(n, "comptime") ? "comptime-for" : "for",
    shape(field(n, "pattern")),
    shape(field(n, "values")),
    ["do", ...all(field(n, "body"))],
  ],
  assert_statement: (n) => ["assert", ...all(n)],
  forall_statement: (n) => [
    "forall",
    ...named(n).filter((c) => c.type === "forall_binding").map(shape),
    ["do", ...all(field(n, "body"))],
  ],
  forall_binding: (n) => [field(n, "name").text, ...(has(n, "in") ? ["in"] : []), shape(named(n)[1])],
  jump_statement: (n) => [...shape(named(n)[0]), ...maybe(field(n, "guard"), (g) => ["if", shape(g)])],
  return: (n) => ["return", ...all(n)],
  finish: (n) => ["finish", ...all(n)],
  break: () => ["break"],
  continue: () => ["continue"],
  panic: (n) => ["panic", ...all(n)],

  // Types.
  named_type: (n) => {
    const name = qualified(n);
    const args = named(n).slice(field(n, "module") ? 2 : 1);
    return args.length > 0 ? [name, ...args.map(shape)] : name;
  },
  option_type: (n) => ["?", ...all(n)],
  unit_type: () => "()",
  tuple_type: (n) => ["tuple", ...all(n)],
  function_type: (n) => [
    "fn",
    named(n).filter((c) => c.field !== "result").map(shape),
    shape(field(n, "result")),
  ],

  // Items.
  module_header: (n) => ["module", field(n, "name").text],
  import: (n) => {
    const names = named(n).slice(1).map((c) => c.text);
    return ["import", named(field(n, "path")).map((c) => c.text).join("/"), ...(has(n, "{") ? [names] : names)];
  },
  function_item: fn,
  function: fn,
  parameters: (n) => ["params", ...all(n)],
  self_parameter: (n) => (has(n, "var") ? ["var", "self"] : "self"),
  parameter: (n) => [
    ...(has(n, "var") ? ["var"] : []),
    ...(has(n, "_") ? ["_"] : []),
    ...maybe(field(n, "label"), (l) => l.text),
    field(n, "name").text,
    shape(field(n, "type")),
  ],
  type_parameters: (n) => ["type-params", ...all(n)],
  type_parameter: (n) => (named(n).length > 1 ? named(n).map((c) => c.text) : n.text),
  type_item: (n) => [
    "type",
    ...flags(n, "pub", "opaque"),
    field(n, "name").text,
    ...maybe(field(n, "type_parameters"), shape),
    ...(field(n, "body") ? [typeBody(field(n, "body"))] : ["built-in"]),
    ...named(n).filter((c) => c.type === "derives").map((d) => ["derive", ...named(d).map((c) => c.text)]),
  ],
  variant: (n) => (named(n).length > 1 ? [named(n)[0].text, ...named(n).slice(1).map(shape)] : named(n)[0].text),
  variant_field: (n) => {
    const type = shape(field(n, "type"));
    return field(n, "label") ? [field(n, "label").text + ":", type] : type;
  },
  record_field: all,
  protocol_item: (n) => [
    "protocol",
    ...flags(n, "pub"),
    field(n, "name").text,
    ...maybe(field(n, "type_parameters"), shape),
    ...all(field(n, "body")),
  ],
  impl_item: (n) => [
    "impl",
    ...flags(n, "pub"),
    shape(field(n, "protocol")),
    "for",
    shape(field(n, "type")),
    ...all(field(n, "body")),
  ],
  derive_item: (n) => [
    "derive",
    ...flags(n, "pub"),
    field(n, "protocol").text,
    "for",
    field(n, "type").text,
    ...all(field(n, "body")),
  ],
  extend_item: (n) => ["extend", ...flags(n, "pub"), shape(field(n, "type")), ...all(field(n, "body"))],
  actor_item: (n) => {
    const protocols = named(n).filter((c) => c.type === "named_type");
    return [
      "actor",
      ...flags(n, "pub"),
      field(n, "name").text,
      ...maybe(field(n, "parameters"), shape),
      ...(protocols.length > 0 ? [[":", ...protocols.map(shape)]] : []),
      ...all(field(n, "body")),
    ];
  },
  test_item: (n) => ["test", TEXT, ...all(field(n, "body"))],
  const_item: (n) => [
    "const",
    ...flags(n, "pub"),
    [...maybe(field(n, "owner"), (o) => o.text), field(n, "name").text].join("."),
    ...maybe(field(n, "type"), shape),
    ...maybe(field(n, "value"), shape),
  ],
  extern_item: (n) => [
    "extern",
    ...flags(n, "pub"),
    TEXT,
    ...maybe(field(n, "library"), () => ["from", TEXT]),
    ...all(field(n, "body")),
  ],
  handler: (n) => ["on", field(n, "name").text, ...signature(n), ...bodyOf(n)],
  state: (n) => ["state", ...all(n)],
};

function shape(node) {
  const make = shapes[node.type];
  if (!make) throw new Error(`no shape for a ${node.type}: ${node.text.slice(0, 60)}`);
  return make(node);
}

function all(node) {
  return named(node).map(shape);
}

const flags = (node, ...names) => names.filter((name) => has(node, name));

const typeBody = (node) =>
  node.type === "variants"
    ? ["variants", ...all(node)]
    : node.type === "record_type"
      ? ["record", ...all(node)]
      : ["alias", shape(node)];

const signature = (node) => [
  ...maybe(field(node, "type_parameters"), shape),
  shape(field(node, "parameters")),
  ...maybe(field(node, "result"), (type) => ["->", shape(type)]),
];

const bodyOf = (node) => maybe(field(node, "body"), (body) => ["body", ...all(body)]);

function fn(node) {
  const name = [...maybe(field(node, "owner"), (o) => o.text), field(node, "name").text].join(".");
  return [
    "fn",
    ...flags(node, "pub", "comptime", "blocking"),
    name,
    ...signature(node),
    ...bodyOf(node),
    ...maybe(field(node, "symbol"), () => ["=", TEXT]),
  ];
}

// With interpolations, the text before, between and after them, even when there is none.
function string(node, tag, whole) {
  const parts = named(node).filter((child) => child.type === "interpolation");
  return parts.length > 0 ? [tag, TEXT, ...parts.flatMap((part) => [...all(part), TEXT])] : whole;
}

/** Where the tree of `root` differs from `dump`, which `mori parse` printed, or null. */
export function difference(root, dump) {
  let at = 0;
  const skip = () => {
    while (/\s/.test(dump[at] ?? "")) at++;
  };
  const text = () => {
    const quoted = /"(?:[^"\\]|\\.)*"/sy;
    quoted.lastIndex = at;
    if (!quoted.test(dump)) return false;
    at = quoted.lastIndex;
    return true;
  };
  const literally = (expected) => {
    if (!dump.startsWith(expected, at)) return false;
    at += expected.length;
    return true;
  };
  const docs = () => {
    skip();
    if (!/^\(doc\s/.test(dump.slice(at, at + 5))) return;
    at += 4;
    do skip();
    while (text());
    literally(")");
    skip();
  };
  const matches = (item) => {
    docs();
    if (item === TEXT) return text();
    if (typeof item === "string") return literally(item) && /[\s()]|^$/.test(dump[at] ?? "");
    if (item[0] === "join") return literally(item[1]) && text();
    if (!literally("(") || !item.every(matches)) return false;
    skip();
    return literally(")");
  };
  const items = root.children.filter((child) => child.type && child.type !== "shebang");
  for (const item of items) {
    const from = at;
    if (!matches(shape(item)))
      return `line ${item.span[0] + 1}: the compiler has ${dump.slice(Math.max(from, at - 60), at + 60)}`;
  }
  skip();
  return at === dump.length ? null : `the compiler has more: ${dump.slice(at, at + 80)}`;
}

/** Whether tree-sitter found an error in the tree, and where. */
export function mistake(node) {
  if (node.type === "ERROR" || node.type === "MISSING") return `line ${node.span[0] + 1}: ${node.text.slice(0, 60)}`;
  for (const child of node.children) {
    const found = child.type && mistake(child);
    if (found) return found;
  }
  return null;
}
