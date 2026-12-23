// A code editor: a textarea, with the same text drawn in color behind it, and a line under what
// the compiler reports. Both share one box and one font, so the letters coincide.

import { highlight } from "./highlight.js";

const escape = (text) => text.replace(/&/g, "&amp;").replace(/</g, "&lt;");

/** Turns the compiler's byte offsets in `text` into JavaScript's string positions. */
export function positions(text) {
  const bytes = new TextEncoder().encode(text);
  const decoder = new TextDecoder();
  return (offset) => decoder.decode(bytes.subarray(0, offset)).length;
}

export class Editor {
  #area;
  #color;
  #marks;
  #numbers;
  #escaped = false;

  constructor(root, { label, onChange }) {
    root.classList.add("editor");
    root.innerHTML = `
      <pre class="numbers" aria-hidden="true"></pre>
      <div class="sheet">
        <pre class="marks" aria-hidden="true"></pre>
        <pre class="color" aria-hidden="true"></pre>
        <textarea spellcheck="false" autocapitalize="off" autocomplete="off" wrap="off"></textarea>
      </div>`;
    this.#numbers = root.querySelector(".numbers");
    this.#marks = root.querySelector(".marks");
    this.#color = root.querySelector(".color");
    this.#area = root.querySelector("textarea");
    this.#area.setAttribute("aria-label", label);
    this.#area.addEventListener("input", () => {
      this.#draw();
      this.mark([]);
      onChange();
    });
    this.#area.addEventListener("keydown", (event) => this.#key(event));
  }

  get value() {
    return this.#area.value;
  }

  /** Replaces the text. */
  set value(text) {
    this.#area.value = text;
    this.#draw();
    this.mark([]);
  }

  /** Replaces the text as typing would, so that undo brings the old text back. */
  rewrite(text) {
    if (text === this.value) return;
    const at = this.#area.selectionStart;
    this.#area.focus();
    this.#area.select();
    if (!document.execCommand("insertText", false, text)) this.value = text;
    this.#area.setSelectionRange(at, at);
  }

  /** Underlines each `{start, end, severity}`, in string positions. */
  mark(spans) {
    const text = this.value;
    let html = "";
    let done = 0;
    for (const { start, end, severity } of spans.toSorted((a, b) => a.start - b.start)) {
      if (start < done) continue;
      const stop = Math.max(end, start + 1);
      html += escape(text.slice(done, start));
      html += `<mark class="${severity}">${escape(text.slice(start, stop)).replace(/^\n?$/, " ")}</mark>`;
      done = stop;
    }
    this.#marks.innerHTML = html + escape(text.slice(done)) + "\n";
  }

  /** Puts the cursor at `position`, in view. */
  goTo(position) {
    this.#area.focus();
    this.#area.setSelectionRange(position, position);
    const line = this.value.slice(0, position).split("\n").length;
    const height = parseFloat(getComputedStyle(this.#area).lineHeight);
    const box = this.#area.closest(".editor");
    box.scrollTop = Math.max(0, (line - 4) * height);
  }

  #draw() {
    this.#color.innerHTML = highlight(this.value) + "\n";
    const lines = this.value.split("\n").length;
    this.#numbers.textContent = Array.from({ length: lines }, (_, i) => i + 1).join("\n");
  }

  // Tab indents, except right after Escape, which leaves the editor to the keyboard.
  #key(event) {
    const insert = (text) => {
      event.preventDefault();
      document.execCommand("insertText", false, text);
    };
    if (event.key === "Tab" && !event.shiftKey && !this.#escaped) insert("  ");
    if (event.key === "Enter" && !event.isComposing && !event.ctrlKey && !event.metaKey) {
      const before = this.value.slice(0, this.#area.selectionStart);
      const line = before.slice(before.lastIndexOf("\n") + 1);
      insert("\n" + /^ */.exec(line)[0] + (/[{(\[]\s*$|->\s*$/.test(line) ? "  " : ""));
    }
    this.#escaped = event.key === "Escape";
  }
}
