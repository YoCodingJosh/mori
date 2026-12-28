<!--
  @component
  A code editor: a textarea, with the same text drawn in color behind it, and a line under what
  the compiler reports. The layers share one box and one font, so their letters coincide. It offers
  what could be written at the cursor, and explains the code under the pointer (D0151).
-->
<script lang="ts" module>
  import type { Completion, Diagnostic } from "../lib/mori.ts";

  /** A part of the text to underline, in string positions. */
  export interface Mark {
    start: number;
    end: number;
    severity: Diagnostic["severity"];
  }

  /** What could be written in place of the text from `start` to the cursor. */
  export interface Completions {
    start: number;
    items: Completion[];
  }

  /** What there is to say of the text from `start` to `end`. */
  export interface Explanation {
    start: number;
    end: number;
    code: string;
    docs: string;
  }

  /** How long the pointer rests on code before it is explained, and how long it may be away. */
  const REST_MS = 300;
  const AWAY_MS = 200;

  const wordBefore = (text: string) => /[\p{L}\p{N}_]*$/u.exec(text)?.[0] ?? "";

  /** Whether what was just typed starts a name, or comes right before one. */
  function asksForName(before: string) {
    const word = wordBefore(before);
    if (word !== "") return !/^\p{N}/u.test(word);
    // Not the dots of a range, nor a number's.
    if (before.endsWith(".")) return !/(?:\.|(?<![\p{L}\p{N}_])\p{N}[\p{N}_]*)\.$/u.test(before);
    return /(?:^|\n)import [^\n]*\/$/.test(before);
  }
</script>

<script lang="ts">
  import { highlight } from "../lib/highlight.ts";
  import { type Anchor, anchorOf, positionAt } from "../lib/place.ts";
  import { escape } from "../lib/text.ts";
  import Explained from "./Explained.svelte";
  import Popup from "./Popup.svelte";

  interface Props {
    value: string;
    marks: Mark[];
    label: string;
    /** Called when the reader changes the text, or `rewrite` does. */
    onedit: () => void;
    complete: (text: string, at: number) => Promise<Completions | null>;
    explain: (text: string, at: number) => Promise<Explanation | null>;
  }
  let { value = $bindable(), marks, label, onedit, complete, explain }: Props = $props();

  let box: HTMLElement;
  let area: HTMLTextAreaElement;
  let color: HTMLElement;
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
    // Only what differs is replaced: redoing the whole text loses its first line in Chrome.
    let start = 0;
    while (start < text.length && text[start] === value[start]) start++;
    let [end, stop] = [value.length, text.length];
    while (end > start && stop > start && value[end - 1] === text[stop - 1]) [end, stop] = [end - 1, stop - 1];
    const piece = text.slice(start, stop);
    area.focus();
    area.setSelectionRange(start, end);
    // Deprecated, but nothing else keeps a textarea's undo history.
    if (!document.execCommand(piece === "" ? "delete" : "insertText", false, piece)) {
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

  // {1 Completion}

  let list = $state.raw<Completions | null>(null);
  let typed = $state("");
  let picked = $state(0);
  /** Whether the reader moved to an item, so that Enter is surely for the list. */
  let moved = false;
  /** Where the name starts that is being asked about, and the one whose list was closed. */
  let asking = -1;
  let dismissed = -1;
  let accepting = false;

  const offered = $derived.by(() => {
    const start = typed.toLowerCase();
    return list?.items.filter(({ text }) => text.toLowerCase().startsWith(start)) ?? [];
  });
  const choice = $derived(offered[picked]);

  function closeList() {
    list = null;
    asking = -1;
  }

  async function suggest() {
    const text = area.value;
    const at = area.selectionStart;
    const start = at - wordBefore(text.slice(0, at)).length;
    asking = start;
    const found = await complete(text, at);
    if (asking !== start) return;
    asking = -1;
    const now = area.selectionStart;
    const since = area.value.slice(at, now);
    // More of the name may have been typed meanwhile, but nothing else.
    const same = now >= at && area.value.startsWith(text.slice(0, at)) && wordBefore(since) === since;
    if (!found || !same || now !== area.selectionEnd || document.activeElement !== area) return;
    explanation = null;
    typed = area.value.slice(found.start, now);
    picked = 0;
    moved = false;
    list = found;
  }

  function oninput(event: Event) {
    onedit();
    hideExplanation();
    const { inputType, data, isComposing } = event as InputEvent;
    if (accepting || isComposing) return;
    const at = area.selectionStart;
    const before = area.value.slice(0, at);
    const start = at - wordBefore(before).length;
    if (start !== dismissed) dismissed = -1;
    if (list?.start === start) {
      typed = before.slice(start);
      picked = 0;
      moved = false;
      return;
    }
    if (asking === start && start < at) return;
    closeList();
    if (inputType === "insertText" && data?.length === 1 && dismissed === -1 && asksForName(before)) {
      void suggest();
    }
  }

  function accept({ text: name, calls }: Completion) {
    if (!list) return;
    // Not when the call is there already, or the rest of a name.
    const called = calls && !/^[\p{L}\p{N}_(]/u.test(area.value.slice(area.selectionEnd));
    const text = called ? `${name}()` : name;
    area.setSelectionRange(list.start, area.selectionStart);
    closeList();
    accepting = true;
    document.execCommand("insertText", false, text);
    accepting = false;
    // A directory's modules come next.
    if (text.endsWith("/")) void suggest();
  }

  /** Whether the list takes the key. */
  function listTakes({ key }: KeyboardEvent) {
    if (!choice) return false;
    if (key === "ArrowDown" || key === "ArrowUp") {
      const step = key === "ArrowDown" ? 1 : -1;
      picked = (picked + step + offered.length) % offered.length;
      moved = true;
      return true;
    }
    if (key === "Escape") {
      dismissed = list?.start ?? -1;
      closeList();
      return true;
    }
    // A name that is already whole needs no completing, so Enter ends its line.
    if (key === "Tab" || (key === "Enter" && (moved || choice.text !== typed))) {
      accept(choice);
      return true;
    }
    return false;
  }

  /** Keeps the picked item in view. */
  const inView = (isPicked: boolean) => (item: HTMLElement) => {
    if (isPicked) item.scrollIntoView({ block: "nearest" });
  };

  // {1 Explanations}

  let explanation = $state.raw<Explanation | null>(null);
  let restTimer: ReturnType<typeof setTimeout> | undefined;
  let awayTimer: ReturnType<typeof setTimeout> | undefined;

  function hideExplanation() {
    clearTimeout(restTimer);
    clearTimeout(awayTimer);
    awayTimer = undefined;
    explanation = null;
  }

  async function show(at: number) {
    const text = area.value;
    const found = await explain(text, at);
    if (area.value === text && !choice) explanation = found;
  }

  // The pointer may cross other code on its way to the explanation, to read it or to copy from it.
  const leave = () => {
    clearTimeout(restTimer);
    if (explanation) awayTimer ??= setTimeout(hideExplanation, AWAY_MS);
  };
  const stay = () => {
    clearTimeout(restTimer);
    clearTimeout(awayTimer);
    awayTimer = undefined;
  };

  function onpointermove({ pointerType, buttons, clientX, clientY }: PointerEvent) {
    if (pointerType !== "mouse" || buttons !== 0) return;
    const at = positionAt(color, value, clientX, clientY);
    if (at !== null && explanation && at >= explanation.start && at < explanation.end) return stay();
    leave();
    if (at === null || choice || /\s/.test(value.charAt(at))) return;
    restTimer = setTimeout(() => {
      stay();
      void show(at);
    }, REST_MS);
  }

  // {1 Places}

  let anchor = $state.raw<Anchor | null>(null);
  /** Counts scrolls, which move the text. */
  let scrolls = $state(0);

  // An effect, since the text has to be on the page to be measured.
  $effect(() => {
    void scrolls;
    const about = choice ? list : explanation;
    anchor = about ? anchorOf(color, value, about.start) : null;
  });

  function onscroll() {
    hideExplanation();
    scrolls++;
  }

  function leaveEditor() {
    closeList();
    hideExplanation();
  }

  // Tab indents, except right after Escape, which leaves the editor to the keyboard.
  function onkeydown(event: KeyboardEvent) {
    const command = event.ctrlKey || event.metaKey;
    if (!event.isComposing && !command && !event.shiftKey && !event.altKey && listTakes(event)) {
      event.preventDefault();
      escaped = false;
      return;
    }
    if (event.ctrlKey && event.code === "Space") {
      event.preventDefault();
      dismissed = -1;
      void suggest();
    }
    if (command && event.key === "i") {
      event.preventDefault();
      closeList();
      void show(area.selectionStart);
    }
    if (/^(Arrow|Home|End|Page|Enter|Tab|Escape)/.test(event.key)) leaveEditor();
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

<svelte:window {onscroll} onresize={onscroll} />

<div id="editor" bind:this={box} {onscroll} class="flex min-h-32 flex-1 overflow-auto max-wide:max-h-[60vh]">
  <pre class="numbers" aria-hidden="true">{numbers}</pre>
  <div class="sheet">
    <pre class="marks" aria-hidden="true">{@html marked + "\n"}</pre>
    <pre bind:this={color} class="color" aria-hidden="true">{@html highlight(value) + "\n"}</pre>
    <textarea
      bind:this={area}
      bind:value
      {oninput}
      {onkeydown}
      {onpointermove}
      onpointerleave={leave}
      onpointerdown={leaveEditor}
      onblur={closeList}
      aria-label={label}
      aria-autocomplete="list"
      aria-controls={choice ? "completions" : undefined}
      aria-activedescendant={choice ? `completion-${picked}` : undefined}
      aria-keyshortcuts="Control+Space Control+I"
      spellcheck="false"
      autocapitalize="off"
      autocomplete="off"
      wrap="off"
    ></textarea>
  </div>
</div>

{#if choice && anchor}
  <Popup at={anchor} side="below">
    <ul id="completions" role="listbox" aria-label="Completions" class="max-h-56 overflow-auto font-mono">
      {#each offered as item, i (item.text)}
        <!-- The editor keeps the focus, and its keys choose. -->
        <!-- svelte-ignore a11y_click_events_have_key_events -->
        <li
          {@attach inView(i === picked)}
          id="completion-{i}"
          role="option"
          aria-selected={i === picked}
          class={["cursor-pointer px-3 py-0.5", i === picked ? "bg-haze" : "hover:bg-mist"]}
          onpointerdown={(event) => event.preventDefault()}
          onclick={() => accept(item)}
        >
          {@html highlight(item.text)}
        </li>
      {/each}
    </ul>
    {#if choice.detail || choice.docs}
      <div class="max-h-40 overflow-auto border-t border-lichen px-3 py-2">
        <Explained code={choice.detail} docs={choice.docs} />
      </div>
    {/if}
  </Popup>
{/if}
<div role="status">
  {#if explanation && anchor && !choice}
    <Popup at={anchor} side="above" onpointerenter={stay} onpointerleave={leave}>
      <div id="explanation" class="max-h-64 overflow-auto px-3 py-2">
        <Explained code={explanation.code} docs={explanation.docs} />
      </div>
    </Popup>
  {/if}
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
