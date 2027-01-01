<!-- @component A walkthrough of the supervision test in examples/chat-room.mori. -->
<script lang="ts">
  import { highlight } from "../lib/highlight.ts";
  import Button from "./Button.svelte";

  type Step = "ready" | "restarted" | "joined";
  const { excerpts, result }: { excerpts: Record<Step, string>; result: string } = $props();
  let step = $state<Step>("ready");
</script>

<section
  id="supervision"
  aria-labelledby="room-title"
  class="grid scroll-mt-6 items-center gap-x-gutter gap-y-6 wide:scroll-mt-10 wide:grid-cols-2"
>
  <div class="space-y-4">
    <h2 id="room-title" class="text-heading">Restart a crashed actor</h2>
    <p class="max-w-[47ch]">
      A supervisor watches this chat room. Ada whispers to <code>nobody</code>,
      a missing guest. The lookup crashes the room.
    </p>
    <div class="flex flex-wrap items-center gap-x-4 gap-y-3 pt-1 text-base">
      <Button
        id="room-action"
        look={step === "joined" ? "outline" : "primary"}
        aria-controls="room-status room-scene room-code"
        onclick={() => (step = step === "ready" ? "restarted" : step === "restarted" ? "joined" : "ready")}
      >{step === "ready" ? "Crash the room" : step === "restarted" ? "Join the room" : "Start over"}</Button>
      <a href="/play?example=chat-room">Open in playground</a>
    </div>
    <p id="room-status" role="status" aria-atomic="true" class="min-h-18 max-w-[46ch] text-base/6 text-cedar">
      {#if step === "ready"}
        Ada is the only guest. What will the next guest see after the crash?
      {:else if step === "restarted"}
        The supervisor restarted the room automatically. The same actor reference now reaches a room
        with no guests and no history.
      {:else}
        The new guest joined through the original reference. Their transcript contains just one line,
        <code>* late joined</code>.
      {/if}
    </p>
  </div>

  <div class="min-w-0">
    <div id="room-scene" class="flex items-center justify-center gap-4 pb-4 phone:gap-8">
      <svg viewBox="0 0 180 120" class="teahouse w-5/12 max-w-48" aria-hidden="true">
        <circle cx="128" cy="36" r="27" class="fill-ginkgo/70" />
        <path class="fill-lichen" d="M2 109 22 57 42 109H2M125 109 148 45 171 109H125" />
        <path class="fill-moss" d="M0 109 13 72 26 109H0M144 109 162 63 180 109H144" />
        <g class={{ restart: step === "restarted" }}>
          <!-- The room changes behind the same doorway. -->
          <path class="fill-cedar" d="M32 52H148V104H32Z M23 104H157V110H23Z" />
          <path class={step === "restarted" ? "fill-mist" : "fill-paper"} d="M38 63H66V99H38Z M114 63H142V99H114Z" />
          <path class="stroke-cedar" stroke-width="2" d="M52 63V99M128 63V99M38 75H66M38 87H66M114 75H142M114 87H142" />
          <path class="fill-soil" d="M72 62H108V104H72Z M10 45Q54 45 72 19H108Q126 45 170 45L157 56H23Z" />
          <path class="fill-moss" d="M62 15H118V21H62Z M15 48H165L157 53H23Z M16 110H164V113H16Z" />
          {#if step !== "restarted"}
            <g class={{ arrive: step === "joined" }}>
              <circle cx="90" cy="79" r="8" class="fill-haze" />
              <path d="M76 103Q76 89 90 89T104 103Z" class={step === "ready" ? "fill-ginkgo" : "fill-lichen"} />
            </g>
          {/if}
        </g>
      </svg>
      <div class="min-w-0 text-base/6">
        <div class="font-mono font-bold">room <span class="text-cedar">Ref[Room]</span></div>
        <dl class="mt-2 grid grid-cols-2 gap-x-3 gap-y-1">
          <dt>Guests</dt>
          <dd id="room-guests" class="text-right font-mono">{step === "ready" ? "ada" : step === "restarted" ? "Empty" : "late"}</dd>
          <dt>Restarts</dt>
          <dd id="room-restarts" class="text-right font-mono">{step === "ready" ? 0 : 1}</dd>
        </dl>
      </div>
    </div>
    <pre id="room-code" class="code min-h-[9rem] bg-paper px-4 py-5 wrap-anywhere whitespace-pre-wrap phone:px-6">{@html highlight(excerpts[step])}</pre>
    <pre class="code bg-soil px-4 py-4 wrap-anywhere whitespace-pre-wrap text-mist phone:px-6">{result}</pre>
  </div>
</section>

<style>
  /* Warm shoji windows go dark while the room is empty. */
  :global(html[data-theme="dark"]) .teahouse {
    --color-cedar: #44716a;
    --color-moss: #69938b;
    --color-lichen: #325452;
    --color-haze: #f9deb4;
    --color-paper: #fae4a1;
  }
  @media (prefers-reduced-motion: no-preference) {
    .restart {
      transform-origin: 90px 110px;
      animation: restart 0.6s ease-in-out;
    }
    .arrive {
      animation: arrive 0.3s ease-out;
    }
    @keyframes restart {
      35% {
        opacity: 0;
        transform: scaleY(0.2);
      }
    }
    @keyframes arrive {
      from {
        opacity: 0;
        transform: translateY(5px);
      }
    }
  }
</style>
