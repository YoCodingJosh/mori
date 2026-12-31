<!-- @component Shell commands that stay readable and selectable without clipboard permission. -->
<script lang="ts">
  const { name, label, commands }: { name: string; label: string; commands: string } = $props();
  let code: HTMLPreElement;
  let status = $state<"idle" | "copied" | "manual">("idle");

  async function copy() {
    try {
      await navigator.clipboard.writeText(commands);
      status = "copied";
    } catch {
      code.focus({ preventScroll: true });
      window.getSelection()?.selectAllChildren(code);
      status = "manual";
    }
  }

  $effect(() => {
    if (status !== "copied") return;
    const timer = setTimeout(() => (status = "idle"), 2500);
    return () => clearTimeout(timer);
  });
</script>

<div class="code-on-soil bg-soil text-mist">
  <div class="flex items-center justify-between gap-3 border-b border-lichen/25 px-4 text-base phone:px-6">
    <span class="text-lichen">{label}</span>
    <button
      type="button"
      id="copy-{name}"
      aria-label="Copy {label.toLowerCase()} commands"
      class="flex min-h-11 cursor-pointer items-center gap-2 font-bold hover:text-ginkgo"
      onclick={copy}
    >
      <svg aria-hidden="true" width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round">
        {#if status === "copied"}
          <path d="m2 8 4 4 8-8" />
        {:else}
          <rect x="5.5" y="5.5" width="9" height="9" rx="1.5" />
          <path d="M3 10.5A1.5 1.5 0 0 1 1.5 9V3A1.5 1.5 0 0 1 3 1.5h6A1.5 1.5 0 0 1 10.5 3" />
        {/if}
      </svg>
      {status === "copied" ? "Copied" : "Copy"}
    </button>
  </div>
  <pre
    id="commands-{name}"
    bind:this={code}
    tabindex="-1"
    class="code py-4 pr-4 pl-9 wrap-anywhere hyphens-none whitespace-pre-wrap phone:pr-6 phone:pl-11"
  >{#each commands.split("\n") as line, i}{i ? "\n" : ""}<span>{line}</span>{/each}</pre>
  <div id="status-{name}" role="status" class={status === "manual" ? "px-4 pb-4 text-base phone:px-6" : "sr-only"}>
    {#if status === "manual"}
      Copy the selected commands manually.
    {:else if status === "copied"}
      {label} commands copied.
    {/if}
  </div>
</div>

<style>
  /* Mark the start of each command even when it wraps. Prompts stay out of copied text. */
  pre span::before {
    content: "$" / "";
    display: inline-block;
    width: 2ch;
    margin-left: -2ch;
    color: var(--color-ginkgo);
  }
</style>
