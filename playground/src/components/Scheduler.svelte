<!-- @component A hands-on example of the counter race, independent of Mori’s seeded replay. -->
<script lang="ts">
  import { tick } from "svelte";
  import { highlight } from "../lib/highlight.ts";
  import Button from "./Button.svelte";

  interface Client {
    name: string;
    seen: number | null;
    done: boolean;
  }

  const clients = (): Client[] => ["Ada", "Grace"].map((name) => ({ name, seen: null, done: false }));
  const read = "let seen = counter.get()";
  const write = "counter.set(seen + 1)";
  const add = "counter.add(1)";
  const challenge = "Choose who reads first. Can you make the counter end at 1?";

  let scheduler: HTMLElement;
  let actors = $state(clients());
  let count = $state(0);
  let fixed = $state(false);
  let line = $state("");
  let story = $state(challenge);
  const bothReadZero = $derived(actors.every((client) => client.seen === 0));

  function action(actor: Client) {
    if (actor.done) return "Done";
    if (fixed) return "Add 1";
    return actor.seen === null ? "Read" : `Write ${actor.seen + 1}`;
  }

  // Move past a button that just became disabled, or back to the actors after a reset.
  async function focusNext() {
    await tick();
    scheduler.querySelector<HTMLButtonElement>("button:enabled")?.focus();
  }

  function start(useAdd: boolean) {
    fixed = useAdd;
    count = 0;
    actors = clients();
    line = "";
    story = fixed
      ? "Each actor now sends one add message. Can the order still change the result?"
      : challenge;
    focusNext();
  }

  function step(actor: Client) {
    if (!fixed && actor.seen === null) {
      actor.seen = count;
      line = read;
      story = bothReadZero
        ? "Both actors read 0. Each will write 1, whichever goes first."
        : count === 0
          ? `${actor.name} read 0. Write now or let the other actor read first.`
          : `${actor.name} read 1. The next write will bring the count to 2.`;
      return;
    }

    // Only add uses the current count. A set uses the value this actor read earlier.
    count = (actor.seen ?? count) + 1;
    actor.done = true;
    line = fixed ? add : write;
    if (actors.every((client) => client.done)) {
      story = fixed
        ? "Both updates counted. The counter finishes each add before it handles the next."
        : count === 1
          ? "One update lost. Both actors read 0 and wrote 1, so the second write changed nothing."
          : "Both updates counted. Try letting both actors read before either writes.";
    } else if (fixed) {
      story = `${actor.name} added 1 in a single message. The next add will start from 1.`;
    } else {
      story = bothReadZero
        ? `${actor.name} wrote 1. The other actor still holds 0.`
        : `${actor.name} wrote 1. The other actor will now read 1.`;
    }
    focusNext();
  }
</script>

<section
  id="scheduler"
  bind:this={scheduler}
  aria-labelledby="scheduler-title"
  class="grid items-center gap-x-gutter gap-y-5 py-6 wide:grid-cols-2 wide:py-8"
>
  <div>
    <h3 id="scheduler-title" tabindex="-1" class="font-serif text-2xl/7 font-bold phone:text-3xl">
      Can you lose an update?
    </h3>
    <p class="mt-2 text-base/6 text-lichen">
      Try a message order of your own. The original failure stays available for replay.
    </p>
    <div class="mt-5 grid max-w-lg grid-cols-[1fr_auto_1fr] items-center gap-2 text-center">
      {#each actors as actor (actor.name)}
        <div class="grid justify-items-center gap-1">
          <span class="font-serif text-xl/6 font-bold">{actor.name}</span>
          <span class="font-mono text-sm text-lichen">
            {actor.seen !== null ? `Read ${actor.seen}` : actor.done ? "Sent +1" : "Ready"}
          </span>
          <button
            type="button"
            id={actor.name.toLowerCase()}
            aria-label="{actor.name} · {action(actor)}"
            disabled={actor.done}
            class="mt-1 min-h-11 w-full max-w-28 cursor-pointer rounded-[3px] border-[1.5px] text-base font-bold enabled:hover:bg-mist/10 disabled:cursor-default disabled:border-transparent disabled:text-lichen"
            onclick={() => step(actor)}
          >
            {action(actor)}
          </button>
        </div>
      {/each}
      <div class="col-start-2 row-start-1 flex size-20 flex-col items-center justify-center rounded-full bg-ginkgo text-soil phone:size-26">
        <span id="count" class="font-serif text-4xl/none font-bold phone:text-5xl">{count}</span>
        <span class="font-mono text-sm">Counter</span>
      </div>
    </div>
  </div>
  <div class="grid gap-4">
    <div class="code min-h-[3.2em] font-mono wide:text-lg/7">
      {#each fixed ? [add] : [read, write] as call (call)}
        <div class={["border-l-3 pl-3", line === call ? "border-ginkgo bg-ginkgo/10" : "border-transparent"]}>
          {@html highlight(call)}
        </div>
      {/each}
    </div>
    <p role="status" aria-atomic="true" class="min-h-18 text-base/6 phone:min-h-12">
      <span class="sr-only">Counter {count}. </span><span id="schedule-story">{story}</span>
    </p>
    <div class="flex flex-wrap items-center gap-x-5 gap-y-2">
      <Button id="toggle-add" onclick={() => start(!fixed)}>{fixed ? "Try get + set" : "Try add(1)"}</Button>
      <Button id="start-over" look="plain" onclick={() => start(fixed)}>Start over</Button>
    </div>
  </div>
</section>
