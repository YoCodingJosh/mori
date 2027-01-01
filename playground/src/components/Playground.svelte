<script lang="ts">
  import { onMount, tick, type Snippet } from "svelte";
  import { Session } from "../lib/session.svelte.ts";
  import Button from "./Button.svelte";
  import Editor from "./Editor.svelte";
  import Problems from "./Problems.svelte";
  import Tabs from "./Tabs.svelte";

  /** The logo, title and theme switch. */
  const { children }: { children: Snippet } = $props();

  const session = new Session();
  const failure = $derived(session.failure);
  const guide = $derived(
    session.original &&
      !session.modified &&
      session.view === "output" &&
      !session.running &&
      (session.output.length === 0 || session.mode !== session.original.mode),
  );
  let editor: Editor;
  let result: HTMLElement;

  onMount(async () => {
    session.rewrite = (text) => editor.rewrite(text);
    await session.start();
    await tick();
    // For the browser's console, and for the tests.
    Object.assign(globalThis, { mori: session.mori });
    document.body.dataset["ready"] = "";
  });

  async function run(mode = session.mode) {
    if (!(await session.run(mode))) return;
    await tick();
    // On a phone the result can be entirely below the editor.
    if (result.getBoundingClientRect().top > window.innerHeight / 2) result.scrollIntoView();
  }

  function onkeydown(event: KeyboardEvent) {
    if (event.key === "Enter" && (event.ctrlKey || event.metaKey)) {
      event.preventDefault();
      run();
    }
  }

  const field = "rounded-[3px] border-[1.5px] border-moss bg-paper px-2 py-1 text-[0.95rem]";
</script>

<svelte:window {onkeydown} onhashchange={() => session.restore()} />

<header class="flex flex-wrap items-center gap-x-4 gap-y-2 bg-mist px-3 py-2.5 phone:px-5 wide:gap-x-5">
  {@render children()}
  <label class="inline-flex min-w-0 items-center gap-2 max-phone:w-full">
    Example
    <select
      id="example"
      class="{field} min-w-0 max-phone:flex-1 phone:max-w-60"
      value={session.example}
      onchange={(event) => session.pick(event.currentTarget.value)}
    >
      {#if session.shared}
        <option value="">Shared program</option>
      {/if}
      {#each Object.entries(session.examples) as [name, { title }] (name)}
        <option value={name}>{title}</option>
      {/each}
    </select>
  </label>
  <!-- Open in their own tabs, since leaving the page would lose the drafts. -->
  <nav class="flex flex-wrap gap-x-4 gap-y-2">
    <a href="/docs/std" target="_blank">Standard library</a>
    <a href="/licenses" target="_blank">Licenses</a>
  </nav>
  <div class="flex flex-wrap items-center gap-2 max-[24rem]:[&_button]:px-2 max-phone:[&_button]:min-h-11 wide:ml-auto">
    {#each [["run", "Run"], ["test", "Test"]] as const as [mode, title] (mode)}
      <Button
        id={mode}
        small
        look={session.mode === mode ? "primary" : "outline"}
        title={mode === "run" ? "Run a script or main function" : "Run the tests in this file"}
        aria-describedby={guide ? "guide" : undefined}
        onclick={() => run(mode)}
      >
        {title}
      </Button>
    {/each}
    <Button id="stop" small hidden={!session.running} onclick={() => session.stop()}>Stop</Button>
    <Button id="format" small onclick={() => session.format()}>Format</Button>
    <Button id="share" small onclick={() => session.share()}>Copy link</Button>
  </div>
  <p class="w-full text-sm wide:hidden">Run starts a script. Test runs the file’s tests.</p>
</header>

<main class="grid min-h-0 flex-1 wide:grid-cols-2">
  <section class="flex min-h-0 min-w-0 flex-col" aria-label="Program">
    <div class="flex flex-wrap items-center gap-x-6 gap-y-2 px-5 py-2.5">
      <label class="inline-flex items-center gap-2">
        File
        <input id="file" class="{field} font-mono" bind:value={session.file} spellcheck="false" size="18" />
      </label>
      {#if session.modified}
        <Button id="reset" look="plain" onclick={() => session.pick(session.example, true)}>
          {session.example ? "Reset example" : "Reset program"}
        </Button>
      {/if}
      {#if session.seed}
        <span class="bg-ginkgo px-2.5 py-0.5 text-soil">
          <span id="seed-text">Replaying seed {session.seed}</span>
          <Button id="unseed" look="plain" onclick={() => session.unseed()}>Use every schedule</Button>
        </span>
      {/if}
    </div>
    <Editor
      bind:this={editor}
      bind:value={session.source}
      marks={session.marks}
      label="Program"
      onedit={() => session.edited()}
      complete={(text, at) => session.complete(text, at)}
      explain={(text, at) => session.explain(text, at)}
    />
    <Problems
      diagnostics={session.diagnostics}
      file={session.file.trim() || "main.mori"}
      stale={session.stale}
      ongo={(problem) => editor.goTo(session.startOf(problem))}
      onfix={(fix) => session.apply(fix)}
    />
    <details class="px-5 py-2.5" bind:open={session.inputsOpen}>
      <summary class="cursor-pointer">Arguments and input</summary>
      <label class="mt-3 grid gap-1">
        Arguments, one to a line
        <textarea id="args" class="{field} font-mono" bind:value={session.args} rows="2" spellcheck="false"></textarea>
      </label>
      <label class="mt-3 grid gap-1">
        Standard input
        <textarea id="input" class="{field} font-mono" bind:value={session.input} rows="5" spellcheck="false"></textarea>
      </label>
    </details>
  </section>

  <section
    bind:this={result}
    class="flex min-h-0 min-w-0 flex-col bg-soil text-mist max-wide:min-h-[60vh]"
    aria-label="Result"
  >
    <Tabs view={session.view} onshow={(view) => session.show(view)} />
    {#if guide}
      <p id="guide" class="max-w-none px-5 pt-4 text-lichen">
        {#if session.example === "counter"}
          Choose <strong class="text-mist">Test</strong> to find the race. One schedule will fail on purpose.
        {:else if session.original?.mode === "test"}
          Choose <strong class="text-mist">Test</strong> to run the tests in this file.
        {:else}
          Choose <strong class="text-mist">Run</strong> to start this program.
        {/if}
        <span class="max-wide:hidden">
          {#if session.original?.mode === "test"}
            Run starts a script or its <code>main</code> function.
          {:else}
            Test runs the file’s <code>test</code> blocks.
          {/if}
        </span>
      </p>
    {/if}
    {#if session.view === "output" && session.usesEval}
      <p class="max-w-none bg-[#1c463c] px-5 py-2.5">
        The playground does not enforce the byte budget of Mori.eval. It does enforce the reduction
        budget.
      </p>
    {/if}
    <!-- The box is always there, so that a screen reader says when the notice comes. -->
    <div role="status">
      {#if session.view === "output" && session.outdated}
        <p id="outdated" class="max-w-none border-l-4 border-ginkgo bg-[#1c463c] px-5 py-2.5">
          Previous run · code or inputs changed
        </p>
      {/if}
    </div>
    <div
      id="pane"
      class="code font-mono min-h-24 flex-1 overflow-auto px-5 py-4 wrap-anywhere whitespace-pre-wrap"
      role="tabpanel"
      aria-labelledby="tab-{session.view}"
      tabindex="0">{#if session.view === "output"}{#each session.output as { stream, text }}<span
            class={stream === "stderr" ? "text-[#f1cf7a]" : ""}>{text}</span
          >{/each}{:else}{session.compiled}{/if}</div>
    {#if session.view === "output" && failure}
      <div id="failure" class="flex flex-wrap items-center gap-2 bg-ginkgo px-5 py-2.5 text-soil">
        <p class="flex-[1_1_18rem]">
          {#if failure.replayed}
            Seed {failure.seed} failed again. Edit the program and test it with the same seed, or use every
            schedule.
          {:else}
            Run {failure.run} of {failure.runs} failed. Its seed, {failure.seed}, replays it.
          {/if}
        </p>
        {#if !failure.replayed}
          <Button id="replay" small onclick={() => session.replay()}>Replay this run</Button>
        {/if}
        <Button id="share-run" small onclick={() => session.share(failure.program)}>Copy link to this run</Button>
      </div>
    {/if}
    <p id="status" class="max-w-none border-t border-[#2b5a4d] px-5 py-2.5 text-lichen" role="status">
      {session.status}
    </p>
  </section>
</main>
