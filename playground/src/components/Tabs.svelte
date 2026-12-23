<script lang="ts">
  import type { View } from "../lib/session.svelte.ts";

  const { view, onshow }: { view: View; onshow: (view: View) => void } = $props();

  const tabs: [View, string][] = [
    ["output", "Output"],
    ["core", "Core"],
    ["nir", "Native IR"],
    ["c", "C"],
  ];
  let list: HTMLElement;

  // The arrows move between tabs, and Tab leaves them.
  function onkeydown({ key }: KeyboardEvent) {
    const step = key === "ArrowRight" ? 1 : key === "ArrowLeft" ? -1 : 0;
    if (step === 0) return;
    const at = tabs.findIndex(([name]) => name === view);
    const [next] = tabs[(at + step + tabs.length) % tabs.length] ?? tabs[0]!;
    list.querySelector<HTMLElement>(`#tab-${next}`)?.focus();
    onshow(next);
  }
</script>

<div bind:this={list} class="flex gap-6 px-5 pt-2" role="tablist">
  {#each tabs as [name, title] (name)}
    <button
      role="tab"
      id="tab-{name}"
      aria-controls="pane"
      aria-selected={view === name}
      tabindex={view === name ? 0 : -1}
      class="cursor-pointer border-b-3 border-transparent py-1.5 leading-[1.4] aria-selected:border-ginkgo aria-selected:font-bold"
      onclick={() => onshow(name)}
      {onkeydown}
    >
      {title}
    </button>
  {/each}
</div>
