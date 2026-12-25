// The colors, as VS Code's own tokenizer gives them.

import assert from "node:assert/strict";
import { readFile, readdir } from "node:fs/promises";
import { createRequire } from "node:module";
import { test } from "node:test";
import oniguruma from "vscode-oniguruma";
import textmate from "vscode-textmate";

const at = (path) => new URL(path, import.meta.url);
const wasm = createRequire(import.meta.url).resolve("vscode-oniguruma/release/onig.wasm");
await oniguruma.loadWASM(await readFile(wasm));

const registry = new textmate.Registry({
  onigLib: Promise.resolve({
    createOnigScanner: (sources) => new oniguruma.OnigScanner(sources),
    createOnigString: (text) => new oniguruma.OnigString(text),
  }),
  loadGrammar: async () =>
    textmate.parseRawGrammar(
      await readFile(at("../syntaxes/mori.tmLanguage.json"), "utf8"),
      "mori.json",
    ),
});
const grammar = await registry.loadGrammar("source.mori");

/** Each token of `text`, with its innermost scope less `.mori`. */
function tokens(text) {
  let state = textmate.INITIAL;
  return text.split("\n").flatMap((line) => {
    const read = grammar.tokenizeLine(line, state);
    state = read.ruleStack;
    return read.tokens.map((t) => ({
      text: line.slice(t.startIndex, t.endIndex),
      scope: t.scopes.at(-1).replace(/\.mori$/, ""),
      scopes: t.scopes.join(" "),
    }));
  });
}

const scopeOf = (source, piece) => tokens(source).find((t) => t.text.trim() === piece)?.scope;

test("every keyword of the lexer has a keyword's color", async () => {
  const lexer = await readFile(at("../../../lib/syntax/token.ml"), "utf8");
  const table = lexer.match(/let keyword_text = function\n([\s\S]*?)\n\n/)[1];
  const keywords = [...table.matchAll(/-> "(\w+)"/g)].map((m) => m[1]);
  assert.ok(keywords.length > 30);
  for (const word of keywords)
    assert.match(scopeOf(word, word), /^(keyword|storage|constant\.language|variable\.language)/, word);
  assert.equal(scopeOf("fnord", "fnord"), "variable.other");
});

test("`within` is a keyword only after a call", () => {
  assert.equal(scopeOf("store.save() within 1s", "within"), "keyword.control");
  assert.equal(scopeOf("store.each { it } within 1s", "within"), "keyword.control");
  assert.equal(scopeOf("let within = 1s", "within"), "variable.other");
  assert.equal(scopeOf("f(within)", "within"), "variable.other");
});

test("names, numbers and strings", () => {
  const line = 'pub fn Point.scale(self, by k: Float) -> Point { k * 2.5 }';
  assert.equal(scopeOf(line, "pub"), "storage.modifier");
  assert.equal(scopeOf(line, "scale"), "entity.name.function");
  assert.equal(scopeOf(line, "Point"), "entity.name.type");
  assert.equal(scopeOf(line, "2.5"), "constant.numeric");
  assert.equal(scopeOf("sleep(250ms)", "sleep"), "entity.name.function.call");
  assert.equal(scopeOf("sleep(250ms)", "ms"), "keyword.other.unit");
  assert.equal(scopeOf("1..<10", ".."), undefined);
  assert.equal(scopeOf("1..<10", "..<"), "keyword.operator");
  assert.equal(scopeOf("/// Adds.", "/// Adds."), "comment.line.documentation");
  assert.equal(scopeOf('~d"2026-01-01"', "~d"), "entity.name.function.sigil");
});

test("an interpolation holds code, with braces and strings of its own", () => {
  const source = '"a #{f({ x: "}" }, y)} b" z';
  assert.equal(scopeOf(source, "y"), "variable.other");
  assert.equal(scopeOf(source, "b\""), undefined);
  assert.match(tokens(source).find((t) => t.text === " b").scopes, /string/);
  assert.doesNotMatch(tokens(source).find((t) => t.text.trim() === "z").scopes, /string/);
  assert.equal(scopeOf('"\\#{x}"', "x"), undefined);
});

test("a slash divides after a value, and starts a regex elsewhere", () => {
  const regex = (source) => tokens(source).filter((t) => /string\.regexp/.test(t.scopes)).map((t) => t.text);
  assert.deepEqual(regex("a / b / c"), []);
  assert.deepEqual(regex("f(x) / 2 / g"), []);
  assert.deepEqual(regex('let r = /[a-z/"]+\\/#{1,6}/i'), ['/[a-z/"]+\\/#{1,6}/']);
  assert.deepEqual(regex("  /^a b/ -> 1"), ["/^a b/"]);
  assert.deepEqual(regex("let x = 1 // a / b"), []);
});

test("nothing in the corpus leaves a string or a brace open", async () => {
  const examples = at("../../../examples/");
  for (const file of (await readdir(examples)).filter((f) => f.endsWith(".mori"))) {
    const source = await readFile(new URL(file, examples), "utf8");
    const last = tokens(`${source}\nend_of_file`).at(-1);
    assert.equal(last.scopes, "source.mori variable.other.mori", file);
  }
});
