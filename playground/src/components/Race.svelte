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

  interface Props {
    /** The program that races, and the one that does not. */
    racing: string;
    fixed: string;
    children: Snippet;
  }
  const { racing, fixed, children }: Props = $props();

  const RUNS = 100;
  let mori: Mori | undefined;
  let forest: Forest;
  let start: HTMLElement;
  let demo: HTMLElement;

  let ready = $state(false);
  let running = $state(false);
  let isFixed = $state(false);
  /** The seed of the run that failed. */
  let seed = $state("");
  let report = $state({ text: "", failed: false });
  let story = $state("How can two increments add up to one? Each tree is a test run.");
  const source = $derived(isFixed ? fixed : racing);
  const waits = $derived(running || !ready);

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

  // Loading starts early but not first, so the page draws before it.
  onMount(() => {
    const load = () => (mori ??= new Mori());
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
    if (answer.exit === undefined) throw new Error(answer.failed ?? answer.error ?? "it was stopped");
    return printed;
  }

  /** Runs the test, all of its schedules or only the one `only` gives. */
  async function run(only = "") {
    running = true;
    // Keep the trees in view while making room below them for the result.
    if (demo.getBoundingClientRect().top > window.innerHeight * 0.4) {
      const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
      demo.scrollIntoView({ behavior: still ? "instant" : "smooth" });
    }
    try {
      const printed = await test(only);
      const failure = failingRun(printed);
      if (only) {
        story = `Seed ${only} reproduces the lost update. Run the simulation with that seed to replay the same schedule locally or in CI.`;
      } else if (failure) {
        await forest.show(failure.run - 1, true);
        seed = failure.seed;
        story = `Run ${failure.run} failed after ${failure.run - 1} passed. Ada and Grace both read zero, then both wrote one. One update was lost.`;
      } else {
        await forest.show(RUNS, false);
        story =
          "All 100 schedules pass. The highlighted lines replace get and set with a single add message. No other message can interrupt the update.";
      }
      report = { text: printed, failed: failure !== null };
    } catch (error) {
      report = { text: `Mori could not run here: ${(error as Error).message}`, failed: true };
    } finally {
      running = false;
    }
  }

  async function switchProgram() {
    isFixed = !isFixed;
    seed = "";
    story = isFixed ? "Testing the new add handler…" : "Testing the original counter…";
    report = { text: "", failed: false };
    await run();
    // The button that was pressed is gone.
    await tick();
    start.querySelector("button")?.focus({ preventScroll: true });
  }
</script>

<section class="flex min-h-[min(65svh-var(--spacing-header),43rem)] flex-col bg-mist">
  {@render children()}
  <Forest bind:this={forest} count={RUNS} label="100 trees, one for each run of the test. {story}" />
</section>

<section
  bind:this={demo}
  class="code-on-soil grid scroll-mt-[calc(min(30svh,18rem)-var(--spacing-header))] items-start gap-x-gutter gap-y-10 bg-soil px-edge pt-5 pb-16 text-mist phone:pt-8 wide:grid-cols-2"
  aria-labelledby="race-title"
>
  <div class="grid min-w-0 gap-3 min-[22rem]:gap-4 phone:gap-6 wide:sticky wide:top-[calc(var(--spacing-header)+2rem)]">
    <div>
      <h2 id="race-title" class="text-[clamp(1.3rem,3vw,2.5rem)]">Race conditions have seeds</h2>
      <p id="story" class="mt-2 max-phone:text-base max-phone:leading-normal" aria-live="polite">{story}</p>
    </div>
    <div
      bind:this={start}
      class={["flex flex-wrap items-center gap-x-4 gap-y-3", running && "[&_button]:opacity-55"]}
    >
      <Button id="run" look="primary" disabled={waits} onclick={() => run()}>Run 100 schedules</Button>
      {#if seed}
        <Button id="replay" disabled={waits} onclick={() => run(seed)}>Replay the failing run</Button>
        <Button id="fix" disabled={waits} onclick={switchProgram}>Fix the race</Button>
      {:else if isFixed}
        <Button id="original" disabled={waits} onclick={switchProgram}>Run the original race</Button>
      {/if}
      <a href="/play?example={isFixed ? 'counter-fixed' : 'counter'}">Edit it in the playground</a>
    </div>
    <div role="status">
      {#if report.text}
        <pre
          id="report"
          class={[
            "code border-l-4 pl-4 wrap-anywhere whitespace-pre-wrap",
            report.failed ? "border-ginkgo" : "border-moss",
          ]}>{report.text}</pre>
      {/if}
    </div>
    <p class="text-base">
      New to Mori? <a href="/docs/tour">Tour the language</a>. To look for races in your own tests,
      <a href="/docs#explore">explore schedules on the command line</a>.
    </p>
  </div>
  <pre id="source" class="code">{@html code}</pre>
</section>

<style>
  #source :global(mark) {
    display: inline-block;
    min-width: 100%;
    background: color-mix(in srgb, var(--color-ginkgo) 14%, transparent);
    box-shadow: inset 3px 0 var(--color-ginkgo);
    color: inherit;
  }
</style>
