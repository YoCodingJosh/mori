<!-- @component A compiler diagnostic, its suggested edit and the output of the repaired sample. -->
<script lang="ts">
  import { highlight } from "../lib/highlight.ts";
  import type { Diagnostic } from "../lib/mori.ts";
  import { positions } from "../lib/text.ts";
  import Button from "./Button.svelte";
  import Prose from "./Prose.svelte";

  interface Props {
    source: string;
    problem: Diagnostic;
    output: string;
    fixedLink: string;
  }
  const { source, problem, output, fixedLink }: Props = $props();

  let fixed = $state(false);
  // The build checks that this example has one edit. Its offsets are bytes.
  const edit = $derived(problem.fixes[0]!.edits[0]!);
  const at = $derived(positions(source));
  const start = $derived(at(edit.span.start.offset));
  const end = $derived(at(edit.span.end.offset));
  const field = $derived(fixed ? edit.replacement : source.slice(start, end));
</script>

<section
  id="diagnostics"
  aria-labelledby="diagnostic-title"
  class="grid scroll-mt-6 items-center gap-x-gutter gap-y-6 wide:scroll-mt-10 wide:grid-cols-2"
>
  <div class="space-y-4">
    <h2 id="diagnostic-title" class="text-heading">Catch a typo before you run the code</h2>
    <p class="max-w-[47ch]">
      Mori checks the names of regex groups. This pattern captures <code>user</code> and <code>host</code>.
      If you write <code>m.usr</code>, the compiler gives your editor the exact edit to make.
    </p>
    <div class="flex flex-wrap items-center gap-x-4 gap-y-3 pt-1 text-base">
      <Button
        id="diagnostic-fix"
        look={fixed ? "outline" : "primary"}
        aria-controls="diagnostic-source diagnostic-result"
        onclick={() => (fixed = !fixed)}
      >{fixed ? "Undo fix" : "Apply fix"}</Button>
      <a id="diagnostic-play" href={fixed ? fixedLink : "/play?example=parse"}>Open in playground</a>
    </div>
  </div>

  <div class="min-w-0 bg-mist">
    <div class="flex items-start justify-center gap-1 pt-5 text-center font-mono text-3xl/10 phone:text-4xl/12" aria-hidden="true">
      <div>
        <div class={["border-b-2 px-1", fixed ? "border-cedar bg-ginkgo text-soil" : "border-moss"]}>{output.trimEnd()}</div>
        <div class="mt-1 text-sm/5 text-cedar">{edit.replacement}</div>
      </div>
      <span class="text-moss">@</span>
      <div>
        <div class="border-b-2 border-moss px-1">forest</div>
        <div class="mt-1 text-sm/5 text-cedar">host</div>
      </div>
    </div>
    <pre id="diagnostic-source" class="code px-4 py-5 wrap-anywhere whitespace-pre-wrap phone:px-6">{@html highlight(source.slice(0, start))}<mark
        class={fixed ? "bg-ginkgo text-soil" : "bg-transparent text-maple underline decoration-wavy underline-offset-4"}
      >{field}</mark>{@html highlight(source.slice(end).trimEnd())}</pre>
    <div id="diagnostic-result" role="status" aria-atomic="true" class="bg-soil px-4 py-4 text-base/6 text-mist phone:px-6">
      {#if fixed}
        <div>Check passed. <code>m.{field}</code> prints</div>
        <pre id="diagnostic-output" class="font-bold text-ginkgo">{output.trimEnd()}</pre>
      {:else}
        <div>
          <a class="mr-2 font-mono text-ginkgo" href={problem.page}>{problem.code}</a>
          <Prose text={problem.message} />
        </div>
        {#if problem.label}<div><Prose text={problem.label} /></div>{/if}
      {/if}
    </div>
  </div>
</section>
