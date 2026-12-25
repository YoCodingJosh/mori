<!-- @component Code from the compiler, such as a declaration or a type, and its docs. -->
<script lang="ts">
  import { highlight } from "../lib/highlight.ts";
  import Prose from "./Prose.svelte";

  const { code, docs }: { code: string; docs: string } = $props();
</script>

{#if code}
  <p class="max-w-none font-mono wrap-anywhere whitespace-pre-wrap">{@html highlight(code)}</p>
{/if}
{#if docs}
  <p class="max-w-none whitespace-pre-wrap not-first:mt-1.5"><Prose text={docs} /></p>
{/if}
