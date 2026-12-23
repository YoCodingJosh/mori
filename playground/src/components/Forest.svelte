<!--
  @component
  A tree for each run of a simulated test. Trees not run yet stand pale in the mist, a run that
  passed is a cedar in full color, and the one that failed has turned like a ginkgo and fallen.
-->
<script lang="ts">
  const { count, label }: { count: number; label: string } = $props();

  let width = $state(0);
  let height = $state(0);
  let passed = $state(0);
  let failed = $state(false);

  // The same small numbers for the same tree each time, so the forest does not shift.
  const jitter = (n: number) => {
    const x = Math.sin(n * 127.1) * 43758.5453;
    return x - Math.floor(x);
  };

  // Where each tier of branches starts and ends, down the tree, and its share of the width.
  const TIERS = [
    [0, 0.32, 0.42],
    [0.16, 0.52, 0.64],
    [0.34, 0.72, 0.84],
    [0.52, 0.95, 1],
  ] as const;

  // A cedar of height `h` standing at (0, 0), drawn as the logo's trees are.
  function cedar(h: number, slim: number, n: number) {
    const w = h * slim * (0.25 + 0.09 * jitter(n + 7));
    const tiers = TIERS.map(([top, bottom, share]) => {
      const lean = (jitter(n + bottom) - 0.5) * w * 0.12;
      const y = -h * (1 - bottom);
      return `M0 ${-h * (1 - top)}L${(w * share) / 2 + lean} ${y}H${(-w * share) / 2 + lean}Z`;
    });
    const trunk = w * 0.07;
    return `${tiers.join("")}M${-trunk} ${-h * 0.2}H${trunk}V0H${-trunk}Z`;
  }

  // Neighbors stand in different rows. Row 3 is the nearest.
  const ROWS = [3, 0, 2, 1] as const;

  const trees = $derived.by(() => {
    if (width === 0) return [];
    // A narrow page stands the same hundred closer, so each is slimmer.
    const slim = Math.min(1, Math.max(0.4, width / 1200));
    return Array.from({ length: count }, (_, i) => {
      const row = ROWS[i % ROWS.length] ?? 0;
      const near = row / (ROWS.length - 1);
      const size = height * (0.5 + 0.3 * near) * (0.72 + 0.44 * jitter(i));
      const x = ((i + 0.5 + (jitter(i + 50) - 0.5) * 0.9) / count) * width;
      const y = height + 1 - (1 - near) * height * 0.09;
      return { run: i, row, place: `translate(${x} ${y})`, shape: cedar(size, slim, i) };
    });
  });
  const fallen = $derived(failed ? trees[passed] : undefined);

  /** Grows the runs that passed, then fells the next one if `fails`. Resolves when it is done. */
  export async function show(passes: number, fails: boolean) {
    passed = 0;
    failed = false;
    const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
    const pause = (ms: number) => new Promise((resolve) => setTimeout(resolve, still ? 0 : ms));
    while (passed < passes) {
      passed = Math.min(passed + 2, passes);
      await pause(16);
    }
    if (fails) {
      await pause(260);
      failed = true;
      await pause(700);
    }
  }
</script>

<div
  id="forest"
  class="relative min-h-[clamp(6rem,18svh,11rem)] flex-1 overflow-hidden wide:min-h-36"
  role="img"
  aria-label={label}
  bind:clientWidth={width}
  bind:clientHeight={height}
>
  <svg class="absolute inset-0" {width} {height} aria-hidden="true">
    {#each [0, 1, 2, 3] as row (row)}
      <g class="row-{row}">
        {#each trees.filter((tree) => tree.row === row && tree !== fallen) as tree (tree.run)}
          <g transform={tree.place}><path d={tree.shape} class={{ passed: tree.run < passed }} /></g>
        {/each}
      </g>
    {/each}
    <!-- In front of its neighbors, or it would fall unseen. -->
    {#if fallen}
      <g transform={fallen.place}><path d={fallen.shape} class="failed" /></g>
    {/if}
  </svg>
</div>

<style>
  path {
    fill: color-mix(in srgb, #a5c2b5 var(--near), var(--color-mist));
  }
  .row-0 {
    --near: 22%;
    --tree: #86ab9c;
  }
  .row-1 {
    --near: 42%;
    --tree: #5c8a79;
  }
  .row-2 {
    --near: 64%;
    --tree: #336657;
  }
  .row-3 {
    --near: 90%;
    --tree: var(--color-cedar);
  }
  .passed {
    fill: var(--tree);
    animation: grow 0.45s cubic-bezier(0.2, 0.9, 0.3, 1);
  }
  .failed {
    fill: var(--color-ginkgo);
    transform: rotate(82deg);
    animation: fall 0.6s cubic-bezier(0.6, 0, 0.9, 0.5);
  }
  @keyframes grow {
    from {
      transform: scaleY(0.4);
    }
  }
  @keyframes fall {
    from {
      transform: rotate(0deg);
    }
  }
  @media (prefers-reduced-motion: reduce) {
    .passed,
    .failed {
      animation: none;
    }
  }
</style>
