<script lang="ts">
  import type { Diagnostic, Fix } from "../lib/mori.ts";
  import Button from "./Button.svelte";
  import Prose from "./Prose.svelte";

  interface Props {
    diagnostics: Diagnostic[];
    /** The file in the editor, the only one a fix can change. */
    file: string;
    /** Whether the text has changed since, so that a fix may no longer fit it. */
    stale: boolean;
    ongo: (problem: Diagnostic) => void;
    onfix: (fix: Fix) => void;
  }
  const { diagnostics, file, stale, ongo, onfix }: Props = $props();

  const more = (d: Diagnostic) =>
    [d.label, ...d.notes, ...d.details.map((x) => `${x.heading}: ${x.text}`)].filter(
      (text) => text !== null && text !== "",
    ) as string[];
  const applicable = (d: Diagnostic) =>
    d.fixes.filter((fix) => fix.edits.every((edit) => edit.file === file));
</script>

<ul id="problems" class="max-h-[38%] flex-none overflow-auto" aria-label="Problems">
  {#each diagnostics as problem}
    <li
      class={[
        "border-l-4 px-5 py-2.5 not-first:mt-0.5",
        problem.severity === "error" ? "border-maple bg-[#f3e6e1]" : "border-ginkgo bg-[#f7efd8]",
      ]}
    >
      <Button look="plain" onclick={() => ongo(problem)}>
        Line {problem.span.start.line}: <Prose text={problem.message} />
      </Button>
      {#each more(problem) as text}
        <p class="whitespace-pre-wrap"><Prose {text} /></p>
      {/each}
      <div class="mt-1.5 flex flex-wrap items-center gap-x-4 gap-y-2">
        {#each applicable(problem) as fix}
          <Button small disabled={stale} onclick={() => onfix(fix)}>Fix: <Prose text={fix.title} /></Button>
        {/each}
        <a href={problem.page} target="_blank">Explain {problem.code}</a>
      </div>
    </li>
  {/each}
</ul>
