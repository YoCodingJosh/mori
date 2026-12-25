<!--
  @component
  A box over the page beside a place in the text, on the side of its line that has room for it.
-->
<script lang="ts">
  import type { Snippet } from "svelte";
  import type { Anchor } from "../lib/place.ts";

  interface Props {
    at: Anchor;
    /** The side of the line to be on when both have room. */
    side: "above" | "below";
    children: Snippet;
    onpointerenter?: () => void;
    onpointerleave?: () => void;
  }
  const { at, side, children, onpointerenter, onpointerleave }: Props = $props();

  const GAP = 4;
  const EDGE = 8;
  let width = $state(0);
  let height = $state(0);
  let windowWidth = $state(0);
  let windowHeight = $state(0);

  const left = $derived(Math.max(EDGE, Math.min(at.x, windowWidth - width - EDGE)));
  const top = $derived.by(() => {
    const above = at.top - GAP - height;
    const below = at.bottom + GAP;
    const fitsBelow = below + height <= windowHeight - EDGE;
    return (side === "below" ? fitsBelow || above < EDGE : above < EDGE) ? below : above;
  });
</script>

<svelte:window bind:innerWidth={windowWidth} bind:innerHeight={windowHeight} />

<div
  bind:offsetWidth={width}
  bind:offsetHeight={height}
  class="fixed z-10 w-max max-w-[min(34rem,calc(100vw-1rem))] rounded-[3px] border-[1.5px] border-moss bg-paper text-[0.95rem]/[1.5] shadow-[0_6px_20px_rgb(15_43_37/0.2)]"
  style:left="{left}px"
  style:top="{top}px"
  role="presentation"
  {onpointerenter}
  {onpointerleave}
>
  {@render children()}
</div>
