<!--
  @component
  The race on the front page, run by Mori itself: what the trees show is what the test printed.
  Its children are the pitch above the trees.
-->
<script lang="ts">
  import { onMount, tick, type Snippet } from "svelte";
  import { highlight } from "../lib/highlight.ts";
  import { failingRun, Mori } from "../lib/mori.ts";
  import Button from "./Button.svelte";
  import Forest from "./Forest.svelte";
  import Scheduler from "./Scheduler.svelte";
  import ShareRun from "./ShareRun.svelte";

  interface Props {
    /** The program that races, and the one that does not. */
    racing: string;
    fixed: string;
    version: string;
    children: Snippet;
  }
  const { racing, fixed, version, children }: Props = $props();

  const RUNS = 100;
  let mori: Mori | undefined;
  let forest: Forest;
  let start: HTMLElement;
  let explanation: HTMLElement;

  let ready = $state(false);
  let running = $state(false);
  let isFixed = $state(false);
  let expanded = $state(false);
  /** Keep the original run number even when replaying it on its own. */
  let lost = $state<ReturnType<typeof failingRun>>(null);
  let report = $state({ text: "", failed: false });
  /** The trees can't show an error, or a seed that passed, so the output opens to explain it. */
  let unexplained = $state(false);
  let story = $state("Ada and Grace each add one to a counter. Does it always reach two?");
  const source = $derived(isFixed ? fixed : racing);
  const waits = $derived(running || !ready);

  // Keep the crucial lines in view even when the full test is folded away.
  function bump(program: string) {
    const body = /on bump\(\) \{([^}]+)\}/.exec(program)?.[1] ?? "";
    return body.trim().split("\n").map((line) => line.trim());
  }

  // Only the new handler and its call differ between these two samples.
  const code = $derived.by(() => {
    if (!isFixed) return highlight(racing.trimEnd());
    const original = new Set(racing.split("\n"));
    return fixed.trimEnd().split("\n")
      .map((line) => {
        const html = highlight(line);
        return original.has(line) ? html : `<mark>${html}</mark>`;
      })
      .join("\n");
  });

  function unavailable(error: unknown) {
    story = "The simulation couldn’t finish here. You can also run it on the command line.";
    report = { text: `Mori could not run here: ${(error as Error).message}`, failed: true };
    unexplained = true;
  }

  // Loading starts early but not first, so the page draws before it.
  onMount(() => {
    const load = () => {
      try {
        mori ??= new Mori();
      } catch (error) {
        unavailable(error);
      }
    };
    if (document.readyState === "complete") load();
    else addEventListener("load", load, { once: true });
    ready = true;
  });

  async function test(only: string) {
    let printed = "";
    const answer = await (mori ??= new Mori()).ask(
      { op: "test", file: "counter.mori", source, seed: only },
      { onOutput: (_, text) => (printed += text) },
    );
    const failure = failingRun(printed);
    if (answer.exit !== 0 && !failure) throw new Error(answer.failed ?? answer.error ?? (printed || "it was stopped"));
    return { printed, failure };
  }

  /** Runs the test, all of its schedules or only the one `only` gives. */
  async function run(only = "") {
    const focused = document.activeElement;
    running = true;
    story = only
      ? "Replaying the failed schedule…"
      : isFixed ? "Testing the new add handler…" : "Testing the original counter…";
    expanded = false;
    report = { text: "", failed: false };
    unexplained = false;
    // Clear the previous result even if the worker cannot run the new program.
    if (!only) forest.clear();
    // On small screens keep the controls, the trees and the result together.
    const top = start.getBoundingClientRect().top;
    if (top > innerHeight * 0.4 || top < 0) reveal(start);
    try {
      const { printed, failure } = await test(only);
      if (only) {
        if (failure?.seed === only) {
          await forest.fall();
          story = `Seed ${only} reproduced the lost update. The counter ended at 1 again.`;
        } else {
          story = `Seed ${only} didn’t reproduce the lost update. The full output is below.`;
          unexplained = true;
        }
      } else if (failure) {
        await forest.grow(failure.run - 1);
        await forest.fall();
        lost = failure;
        story = `Run ${failure.run} failed after ${failure.run - 1} passed. The counter ended at 1 instead of 2.`;
      } else {
        await forest.grow(RUNS);
        story = "All 100 schedules passed. Ada and Grace both added one and the counter reached two.";
      }
      report = { text: printed, failed: failure !== null };
    } catch (error) {
      unavailable(error);
    } finally {
      running = false;
      // A run can replace the button that started it.
      await tick();
      if (focused instanceof HTMLButtonElement && document.activeElement === document.body) {
        const next = focused.isConnected ? focused : start.querySelector("button");
        next?.focus({ preventScroll: true });
      }
    }
  }

  function switchProgram() {
    isFixed = !isFixed;
    lost = null;
    run();
  }

  function reveal(section: HTMLElement) {
    const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
    section.scrollIntoView({ behavior: still ? "instant" : "smooth" });
  }

  async function toggleExplanation() {
    expanded = !expanded;
    if (expanded) {
      await tick();
      explanation.querySelector("h3")?.focus({ preventScroll: true });
      if (explanation.getBoundingClientRect().bottom > innerHeight) reveal(explanation);
    }
  }
</script>

<section class="flex min-h-[min(65svh-var(--spacing-header),43rem)] flex-col bg-mist">
  <div class="grid items-center gap-x-gutter gap-y-6 px-edge pt-[clamp(0.75rem,10svh-3rem,3.5rem)] pb-3 phone:gap-y-8 wide:grid-cols-2">
    <div>{@render children()}</div>
    <section bind:this={start} aria-labelledby="race-title" class="scroll-mt-4 wide:scroll-mt-24">
      <h2 id="race-title" class="text-[clamp(1.5rem,2.8vw,2.5rem)]">Race conditions have seeds</h2>
      <p id="story" class="mt-2 min-h-[2lh] max-w-[46ch] leading-normal max-phone:text-base" aria-live="polite">{story}</p>
      <div class={["mt-4 flex flex-wrap items-center gap-x-4 gap-y-2 text-cedar phone:mt-5", running && "[&_button]:opacity-60"]}>
        {#if lost}
          <Button id="fix" look="primary" disabled={waits} onclick={switchProgram}>Fix the race</Button>
          <Button id="replay" disabled={waits} onclick={() => run(lost?.seed)}>Replay run {lost.run}</Button>
        {:else if isFixed && (running || (report.text && !report.failed))}
          <Button id="original" look="primary" disabled={waits} onclick={switchProgram}>Run the original race</Button>
          <a href="/play?example=job-queue">Try a job queue</a>
        {:else}
          <Button id="run" look="primary" disabled={waits} onclick={() => run()}>Run 100 schedules</Button>
          <span class="text-base">One tree per run</span>
        {/if}
      </div>
    </section>
  </div>
  <Forest
    bind:this={forest}
    count={RUNS}
    label="100 trees, one for each run of the test. {story}"
    {expanded}
    disabled={waits}
    onexplain={toggleExplanation}
  />
</section>

<section class="code-on-soil bg-soil px-edge text-mist" aria-label="The counter race">
  <div
    id="race-explanation"
    bind:this={explanation}
    hidden={!expanded}
    class="scroll-mt-28 wide:scroll-mt-[min(30svh,16rem)]"
  >
    {#if expanded}
      <Scheduler />
    {/if}
  </div>

  {#if !expanded}
    <div class="grid items-center gap-x-gutter gap-y-4 py-6 phone:py-8 wide:grid-cols-2">
      <div>
        <h3 class="font-serif text-2xl/7 font-bold phone:text-3xl">
          {isFixed ? "One message per actor" : lost ? "One update disappeared" : "Two messages per actor"}
        </h3>
        <p class="mt-2 max-w-[48ch] leading-normal text-lichen max-phone:text-base">
          {#if isFixed}
            Each actor sends <code>add(1)</code>. The counter finishes one addition before handling the next message.
          {:else if lost}
            Ada and Grace both read zero, then both wrote one. The seed lets you replay that exact order of messages.
          {:else}
            Each actor reads the count, adds one and sends the new value back. The schedule decides whose message arrives next.
          {/if}
        </p>
      </div>
      <div class="code font-mono wide:text-lg/7">
        <div class="max-wide:hidden">{@html highlight("on bump() {")}</div>
        <div id="client" class="*:pl-2 wide:*:pl-5">
          {#each bump(racing) as line (line)}
            <div class={{ "text-lichen": isFixed }}>{isFixed ? "− " : ""}{@html highlight(line)}</div>
          {/each}
          {#if isFixed}
            {#each bump(fixed) as line (line)}
              <mark>+ {@html highlight(line)}</mark>
            {/each}
          {/if}
        </div>
        <div class="max-wide:hidden">{"}"}</div>
      </div>
    </div>
  {/if}

  <div class="flex flex-wrap items-center justify-between gap-x-gutter gap-y-3 border-t border-lichen/30 py-5 text-base">
    <div class="flex flex-wrap items-center gap-x-5 gap-y-2">
      {#if expanded}
        <Button id="fix-all" look="primary" onclick={switchProgram}>Fix and rerun all 100</Button>
      {/if}
      {#if lost}
        <ShareRun {source} seed={lost.seed} {version} />
      {:else}
        <a href="/play?example={isFixed ? 'counter-fixed' : 'counter'}">Edit in playground</a>
      {/if}
    </div>
    <div class="flex flex-wrap gap-x-5 gap-y-2">
      <a href="/docs/tour">Tour the language</a>
      <a href="/docs#explore">Explore schedules</a>
    </div>
  </div>
  <details class="border-t border-lichen/30" open={unexplained}>
    <summary class="w-fit cursor-pointer py-4 text-base font-bold">
      {report.text ? "Full test and output" : "Full test"} <span class="ml-2 font-mono font-normal text-lichen">counter.mori</span>
    </summary>
    <div class="grid items-start gap-x-gutter gap-y-6 pb-10 wide:grid-cols-2">
      {#if report.text}
        <pre
          id="report"
          class={["code border-l-4 pl-4 wrap-anywhere whitespace-pre-wrap wide:sticky wide:top-24",
            report.failed ? "border-ginkgo" : "border-lichen"]}>{report.text}</pre>
      {/if}
      <pre id="source" class="code wrap-anywhere whitespace-pre-wrap">{@html code}</pre>
    </div>
  </details>
</section>

<style>
  #source :global(mark),
  #client mark {
    display: inline-block;
    min-width: 100%;
    background: color-mix(in srgb, var(--color-ginkgo) 14%, transparent);
    box-shadow: inset 3px 0 var(--color-ginkgo);
    color: inherit;
  }
</style>
