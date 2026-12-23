<!--
  @component
  A code editor: a textarea, with the same text drawn in color behind it, and a line under what
  the compiler reports. The layers share one box and one font, so their letters coincide.
-->
<script lang="ts" module>
  import type { Diagnostic } from "../lib/mori.ts";

  /** A part of the text to underline, in string positions. */
  export interface Mark {
    start: number;
    end: number;
    severity: Diagnostic["severity"];
  }
</script>

<script lang="ts">
  import { highlight } from "../lib/highlight.ts";
  import { escape } from "../lib/text.ts";

  interface Props {
    value: string;
    marks: Mark[];
    label: string;
    /** Called when the reader changes the text, or `rewrite` does. */
    onedit: () => void;
  }
  let { value = $bindable(), marks, label, onedit }: Props = $props();

  let box: HTMLElement;
  let area: HTMLTextAreaElement;
  let escaped = false;

  const numbers = $derived(value.split("\n").map((_, i) => i + 1).join("\n"));

  const marked = $derived.by(() => {
    let html = "";
    let done = 0;
    for (const { start, end, severity } of marks.toSorted((a, b) => a.start - b.start)) {
      if (start < done) continue;
      const stop = Math.max(end, start + 1);
      // The end of a line or of the file has no width of its own to underline.
      const piece = escape(value.slice(start, stop)).replace(/^\n?$/, " ");
      html += `${escape(value.slice(done, start))}<mark class="${severity}">${piece}</mark>`;
      done = stop;
    }
    return html + escape(value.slice(done));
  });

  /** Replaces the text as typing would, so that undo brings the old text back. */
  export function rewrite(text: string) {
    if (text === value) return;
    const at = area.selectionStart;
    area.focus();
    area.select();
    // Deprecated, but nothing else keeps a textarea's undo history.
    if (!document.execCommand("insertText", false, text)) {
      value = text;
      onedit();
    }
    area.setSelectionRange(at, at);
  }

  /** Puts the cursor at `position`, in view. */
  export function goTo(position: number) {
    area.focus();
    area.setSelectionRange(position, position);
    const line = value.slice(0, position).split("\n").length;
    box.scrollTop = Math.max(0, (line - 4) * parseFloat(getComputedStyle(area).lineHeight));
  }

  // Tab indents, except right after Escape, which leaves the editor to the keyboard.
  function onkeydown(event: KeyboardEvent) {
    const insert = (text: string) => {
      event.preventDefault();
      document.execCommand("insertText", false, text);
    };
    if (event.key === "Tab" && !event.shiftKey && !escaped) insert("  ");
    if (event.key === "Enter" && !event.isComposing && !event.ctrlKey && !event.metaKey) {
      const before = value.slice(0, area.selectionStart);
      const line = before.slice(before.lastIndexOf("\n") + 1);
      const indent = /^ */.exec(line)?.[0] ?? "";
      insert("\n" + indent + (/[{([]\s*$|->\s*$/.test(line) ? "  " : ""));
    }
    escaped = event.key === "Escape";
  }
</script>

<div id="editor" bind:this={box} class="flex min-h-32 flex-1 overflow-auto max-wide:max-h-[60vh]">
  <pre class="numbers" aria-hidden="true">{numbers}</pre>
  <div class="sheet">
    <pre class="marks" aria-hidden="true">{@html marked + "\n"}</pre>
    <pre class="color" aria-hidden="true">{@html highlight(value) + "\n"}</pre>
    <textarea
      bind:this={area}
      bind:value
      oninput={onedit}
      {onkeydown}
      aria-label={label}
      spellcheck="false"
      autocapitalize="off"
      autocomplete="off"
      wrap="off"
    ></textarea>
  </div>
</div>

<style>
  pre,
  textarea {
    margin: 0;
    padding: 0.5rem 0;
    border: 0;
    font: 400 0.95rem/1.6 var(--font-mono);
    font-variant-ligatures: none;
    letter-spacing: 0;
    tab-size: 2;
    white-space: pre;
  }
  .numbers {
    position: sticky;
    left: 0;
    z-index: 1;
    flex: none;
    min-width: 3.5rem;
    height: max-content;
    padding-right: 1rem;
    background: var(--color-paper);
    color: var(--color-moss);
    text-align: right;
  }
  .sheet {
    position: relative;
    flex: 1 0 max-content;
    height: max-content;
    min-height: 100%;
  }
  .marks,
  textarea {
    position: absolute;
    inset: 0;
  }
  /* Bold letters keep their width in a monospace, so the layers still line up. */
  .color {
    padding-right: 2rem;
    pointer-events: none;
  }
  textarea {
    width: 100%;
    height: 100%;
    overflow: hidden;
    outline: none;
    box-shadow: none;
    resize: none;
    background: transparent;
    color: transparent;
    caret-color: var(--color-soil);
  }
  textarea::selection {
    background: color-mix(in srgb, var(--color-ginkgo) 45%, transparent);
  }
  #editor:focus-within {
    box-shadow: inset 3px 0 var(--color-ginkgo);
  }
  .marks {
    color: transparent;
  }
  .marks :global(mark) {
    background: none;
    color: transparent;
    text-decoration: underline wavy var(--color-maple) 1.5px;
    text-decoration-skip-ink: none;
    text-underline-offset: 0.25em;
  }
  .marks :global(:is(.warning, .hole)) {
    text-decoration-color: #a87900;
  }
</style>
