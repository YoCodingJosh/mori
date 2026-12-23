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

  let ready = $state(false);
  let running = $state(false);
  let isFixed = $state(false);
  /** The seed of the run that failed. */
  let seed = $state("");
  let report = $state({ text: "", failed: false });
  let story = $state(
    "Ada and Grace each add one to a counter. Each tree above is one run of the test, on its own schedule.",
  );
  const source = $derived(isFixed ? fixed : racing);
  const waits = $derived(running || !ready);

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
    try {
      const printed = await test(only);
      const failure = failingRun(printed);
      if (only) {
        story = `Seed ${only} breaks it again, the same way. It will on your machine, and in CI.`;
      } else if (failure) {
        await forest.show(failure.run - 1, true);
        seed = failure.seed;
        story = `Run ${failure.run} failed after ${failure.run - 1} passed. Both clients read the counter before either wrote it back, so one update was lost.`;
      } else {
        await forest.show(RUNS, false);
        story =
          "All 100 schedules pass. The counter now adds in one message, so nothing can come between.";
      }
      report = { text: printed, failed: failure !== null };
    } catch (error) {
      report = { text: `Mori could not run here: ${(error as Error).message}`, failed: true };
    } finally {
      running = false;
    }
  }

  async function fix() {
    isFixed = true;
    seed = "";
    await run();
    // The button that was pressed is gone.
    await tick();
    start.querySelector("button")?.focus({ preventScroll: true });
  }
</script>

<section class="flex min-h-[min(82vh,52rem)] flex-col bg-mist">
  {@render children()}
  <Forest bind:this={forest} count={RUNS} label="100 trees, one for each run of the test. {story}" />
</section>

<section
  class="code-on-soil grid items-start gap-x-gutter gap-y-10 bg-soil px-edge pt-8 pb-16 text-mist wide:grid-cols-2"
  aria-label="A race to run"
>
  <div class="grid gap-6 wide:sticky wide:top-8">
    <p id="story" class="min-h-[3.3em]">{story}</p>
    <div
      bind:this={start}
      class={["flex flex-wrap items-center gap-x-4 gap-y-3", running && "[&_button]:opacity-55"]}
    >
      <Button id="run" look="primary" disabled={waits} onclick={() => run()}>Run 100 schedules</Button>
      {#if seed}
        <Button id="replay" disabled={waits} onclick={() => run(seed)}>Replay the failing run</Button>
        <Button id="fix" disabled={waits} onclick={fix}>Fix the race</Button>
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
  </div>
  <pre id="source" class="code">{@html highlight(source.trimEnd())}</pre>
</section>
