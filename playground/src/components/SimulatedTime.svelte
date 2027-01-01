<!-- @component The rate limiter's manual clock only moves when its caller advances it. -->
<script lang="ts">
  import { highlight } from "../lib/highlight.ts";
  import { encode } from "../lib/share.ts";
  import Button from "./Button.svelte";

  // Each row comes from running rate-limiter.mori with that many tokens left.
  interface Result {
    send: string;
    second: number;
    hour: number;
  }
  const { results, source, version }: { results: Result[]; source: string; version: string } = $props();
  const initial = "let time = spawn ManualClock()";
  const prompt = "The clock is paused. Send five requests to spend the tokens.";
  let elapsed = $state(0);
  let tokens = $state(3);
  let marks = $state("");
  let line = $state(initial);
  let story = $state(prompt);
  let input = $state("");
  const example = "/play?example=rate-limiter";
  /** Where the playground link leads, or null when this browser couldn't make one for the session. */
  let link = $state<string | null>(example);

  // The same events on stdin reproduce the whole session, including rejected requests. The last
  // link stays until the next is ready, so it doesn't vanish and return with each click.
  $effect(() => {
    if (!input) {
      link = example;
      return;
    }
    let latest = true;
    encode({ version, file: "rate-limiter.mori", source, input, mode: "run" }).then(
      (hash) => { if (latest) link = "/play" + hash; },
      () => { if (latest) link = null; },
    );
    return () => { latest = false; };
  });
  const time = $derived(
    [Math.floor(elapsed / 3600), Math.floor(elapsed / 60) % 60, elapsed % 60]
      .map((part) => String(part).padStart(2, "0"))
      .join(":"),
  );

  function send() {
    input += "try 5\n";
    marks = results[tokens]!.send;
    const allowed = marks.replaceAll("-", "").length;
    tokens = 0;
    line = "admit(5, through: limiter)";
    story = `${allowed} allowed, ${marks.length - allowed} refused.`;
  }

  function skip(span: "1s" | "1h") {
    input += `wait ${span}\n`;
    const next = results[tokens]!;
    const before = tokens;
    tokens = span === "1s" ? next.second : next.hour;
    elapsed += span === "1s" ? 1 : 3600;
    marks = "";
    line = `time.advance(by: ${span})`;
    if (before === tokens) story = "Already full. The limiter holds at most three tokens.";
    else if (span === "1h") story = "An hour passed. The limiter filled up and stopped at three.";
    else story = "One second passed. One token came back.";
  }

  function reset() {
    input = "";
    elapsed = 0;
    tokens = 3;
    marks = "";
    line = initial;
    story = prompt;
  }
</script>

<section
  id="simulated-time"
  aria-labelledby="clock-title"
  class="grid scroll-mt-6 items-center gap-x-gutter gap-y-7 wide:scroll-mt-10 wide:grid-cols-2"
>
  <div>
    <h2 id="clock-title" class="text-heading">Skip an hour in a click</h2>
    <p class="mt-3 max-w-[46ch] leading-normal text-lichen">
      This rate limiter spends one token per request and earns one back every second.
      Give it a <code>ManualClock</code> to test an hour of waiting instantly.
    </p>
    <div class="mt-5 flex flex-wrap items-center gap-3">
      <Button id="clock-send" look="primary" onclick={send}>Send 5 requests</Button>
      <div class="flex gap-3">
        <Button id="clock-second" onclick={() => skip("1s")}>Skip 1s</Button>
        <Button id="clock-hour" onclick={() => skip("1h")}>Skip 1h</Button>
      </div>
    </div>
    <div class="mt-4 flex flex-wrap items-center gap-x-5 gap-y-2 text-base">
      <Button id="clock-reset" look="plain" onclick={reset}>Start over</Button>
      <a id="clock-play" href={link ?? example}>
        {link ? "Open in playground" : "Open original example"}{#if link && input}<span class="sr-only"> with this input</span>{/if}
      </a>
    </div>
  </div>

  <div class="@container min-w-0 max-w-xl">
    <div class="flex items-end justify-between gap-3">
      <div>
        <p class="text-base text-lichen">Virtual time</p>
        <div id="clock-time" class="font-mono text-[min(10cqi,3.5rem)]/none tabular-nums">{time}</div>
      </div>
      <div class="text-center">
        <p id="clock-tokens" class="mb-1 text-base text-lichen">{tokens} of 3 tokens</p>
        <div class="flex gap-[2cqi]" aria-hidden="true">
          {#each [0, 1, 2] as index (index)}
            <div class="size-[min(13cqi,4rem)] rounded-full border border-dashed border-lichen/70">
              <img
                src="/logo-mark.svg"
                alt=""
                width="64"
                height="64"
                class={[
                  "size-full rounded-full bg-ginkgo p-[18%] motion-safe:transition motion-safe:duration-200",
                  index >= tokens && "scale-50 opacity-0",
                ]}
              />
            </div>
          {/each}
        </div>
      </div>
    </div>
    <div class="mt-5 border-t border-lichen/30 pt-5">
      <pre class="code wide:text-lg/7">{@html highlight(line)}</pre>
      <p role="status" aria-atomic="true" class="mt-2 min-h-12 text-base/6 text-lichen">
        <span class="sr-only">Virtual time {time}. {tokens} of 3 tokens. </span>
        {#if marks}
          <code id="clock-marks" aria-hidden="true" class="mr-2 font-bold tracking-widest text-ginkgo">{marks}</code>
        {/if}
        <span id="clock-result">{story}</span>
      </p>
    </div>
  </div>
</section>
