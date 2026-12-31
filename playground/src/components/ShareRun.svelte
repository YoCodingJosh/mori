<script lang="ts">
  import { tick } from "svelte";
  import { encode } from "../lib/share.ts";
  import Button from "./Button.svelte";

  const { source, seed, version }: { source: string; seed: string; version: string } = $props();

  // Prepare the link before the click so copying still has the user's clipboard permission.
  const link = $derived(
    encode({ version, file: "counter.mori", source, args: [], input: "", mode: "test", seed })
      .then((fragment) => "/play" + fragment),
  );
  let copied = $state(false);
  let manual = $state("");
  let field = $state<HTMLInputElement>();

  async function copy(path: string) {
    const address = new URL(path, location.href).href;
    try {
      await navigator.clipboard.writeText(address);
      manual = "";
      copied = true;
    } catch {
      copied = false;
      manual = address;
      await tick();
      field?.focus();
      field?.select();
    }
  }

  $effect(() => {
    if (!copied) return;
    const timer = setTimeout(() => (copied = false), 2500);
    return () => clearTimeout(timer);
  });
</script>

{#await link then path}
  <a id="open-run" class="text-base" href={path}>Open in playground</a>
  <Button id="share-run" small aria-live="polite" onclick={() => copy(path)}>
    {copied ? "Link copied" : "Copy link to this run"}
  </Button>
  {#if manual}
    <label class="grid w-full min-w-0 gap-1 text-base">
      Copy this link manually
      <input
        bind:this={field}
        class="min-w-0 rounded-[3px] bg-mist px-2 py-1 font-mono text-soil"
        readonly
        value={manual}
      />
    </label>
  {/if}
{:catch}
  <span role="status" class="text-base">This browser couldn’t make a link to this run.</span>
  <a href="/play?example=counter">Edit the example in the playground</a>
{/await}
