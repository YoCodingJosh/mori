// Mori's tokens, for coloring. It only has to look right: the compiler decides what is wrong.

import { escape } from "./text.ts";

type Kind = "comment" | "string" | "number" | "keyword" | "type" | "";

const keywords = new Set(
  ("actor assert async break comptime const continue derive else extend extern false finish fn for forall " +
    "if impl import in let match module on opaque panic protocol pub return self send spawn state " +
    "test todo true try type unsafe var").split(" "),
);

const rules: [Kind | "word" | "space", RegExp][] = [
  ["comment", /\/\/[^\n]*|#![^\n]*/y],
  ["string", /~[a-z]+"[^"\n]*"/y],
  ["number", /0x[0-9a-fA-F_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][-+]?\d+)?(?:ns|us|ms|s|m|h|d)?\b/y],
  ["word", /[\p{L}_][\p{L}\p{N}_]*/uy],
  ["space", /\s+/y],
];

// A `/` starts a regex where a value may start, and otherwise divides.
const beforeValue = /(?:^|[=(\[{,:|&!?~<>+\-*%]|\b(?:match|in|return|finish|assert|if))\s*$/;

// `within` is a word like any other, but after a call.
const afterCall = /[)}][ \t]+$/;

/** The tokens of `text`: `[kind, text]` pairs that join up to it. */
export function tokens(text: string) {
  const found: [Kind, string][] = [];
  const add = (kind: Kind, piece: string) => {
    if (piece !== "") found.push([kind, piece]);
  };

  // Reads code from `i` and returns the position after the closing `}` or at the end of the text.
  function code(i: number, nested: boolean): number {
    let depth = 0;
    while (i < text.length) {
      const c = text.charAt(i);
      if (nested && c === "}" && depth === 0) {
        add("", c);
        return i + 1;
      }
      if (c === "{") depth++;
      if (c === "}") depth--;
      if (c === '"') {
        i = string(i);
        continue;
      }
      if (c === "/" && text[i + 1] !== "/" && beforeValue.test(text.slice(Math.max(0, i - 40), i))) {
        const regex = /\/(?:\\[^\n]|\[(?:\\[^\n]|[^\]\n])*\]|[^/\\\n[])+\/[a-z]*/y;
        regex.lastIndex = i;
        const match = regex.exec(text);
        if (match) {
          add("string", match[0]);
          i += match[0].length;
          continue;
        }
      }
      const rule = rules.find(([, pattern]) => {
        pattern.lastIndex = i;
        return pattern.test(text);
      });
      if (!rule) {
        add("", c);
        i++;
        continue;
      }
      const [kind, pattern] = rule;
      const piece = text.slice(i, pattern.lastIndex);
      if (kind === "word") {
        const upper = /^\p{Lu}/u.test(piece);
        const keyword = keywords.has(piece) || (piece === "within" && afterCall.test(text.slice(0, i)));
        add(keyword ? "keyword" : upper ? "type" : "", piece);
      } else add(kind === "space" ? "" : kind, piece);
      i += piece.length;
    }
    return i;
  }

  function string(start: number) {
    const quote = text.startsWith('"""', start) ? '"""' : '"';
    let from = start;
    let i = start + quote.length;
    while (i < text.length) {
      if (text.startsWith(quote, i)) {
        add("string", text.slice(from, i + quote.length));
        return i + quote.length;
      }
      if (quote === '"' && text[i] === "\n") break;
      if (text[i] === "\\") i += 2;
      else if (text.startsWith("#{", i)) {
        add("string", text.slice(from, i));
        add("", "#{");
        i = code(i + 2, true);
        from = i;
      } else i++;
    }
    i = Math.min(i, text.length);
    add("string", text.slice(from, i));
    return i;
  }

  code(0, false);
  return found;
}

/** `text` as HTML with a class on each token that has a color. */
export function highlight(text: string) {
  return tokens(text)
    .map(([kind, piece]) => (kind ? `<span class="t-${kind}">${escape(piece)}</span>` : escape(piece)))
    .join("");
}
