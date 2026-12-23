// Mori's text and the browser's.

export const escape = (text: string) =>
  text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");

/** Turns the compiler's byte offsets in `text` into JavaScript's string positions. */
export function positions(text: string) {
  const bytes = new TextEncoder().encode(text);
  const decoder = new TextDecoder();
  return (offset: number) => decoder.decode(bytes.subarray(0, offset)).length;
}

/** The lines of `text`, where a last line may end or not. */
export const lines = (text: string) => (text === "" ? [] : text.replace(/\n$/, "").split("\n"));
