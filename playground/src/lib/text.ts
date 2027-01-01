// Mori's text and the browser's.

import type { Fix } from "./mori.ts";

export const escape = (text: string) =>
  text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");

/** Turns the compiler's byte offsets in `text` into JavaScript's string positions. */
export function positions(text: string) {
  const bytes = new TextEncoder().encode(text);
  const decoder = new TextDecoder();
  return (offset: number) => decoder.decode(bytes.subarray(0, offset)).length;
}

/** Apply a single file's fix to the source that Mori checked. The last edit goes first
 * so changing one span doesn't move the others. */
export function applyFix(source: string, fix: Fix) {
  const at = positions(source);
  const edits = fix.edits.toSorted((a, b) => b.span.start.offset - a.span.start.offset);
  for (const { span, replacement } of edits) {
    source = source.slice(0, at(span.start.offset)) + replacement + source.slice(at(span.end.offset));
  }
  return source;
}

/** The byte offset in `text` of the string position `at`. */
export const offsetOf = (text: string, at: number) =>
  new TextEncoder().encode(text.slice(0, at)).length;

/** The lines of `text`, where a last line may end or not. */
export const lines = (text: string) => (text === "" ? [] : text.replace(/\n$/, "").split("\n"));
