<!-- @component The compiler's words, with their `names` as code. -->
<script lang="ts">
  const { text }: { text: string } = $props();
</script>

{#each text.split("`") as part, i}{#if i % 2}<code>{part}</code>{:else}{part}{/if}{/each}
