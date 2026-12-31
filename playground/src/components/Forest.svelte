<!--
  @component
  A tree for each run of a simulated test. Trees not run yet stand pale in the mist, a run that
  passed is a cedar in full color, and the one that failed has turned like a ginkgo and fallen.
-->
<script lang="ts">
  interface Props {
    count: number;
    label: string;
    expanded: boolean;
    disabled?: boolean;
    onexplain: () => void;
  }
  const { count, label, expanded, disabled = false, onexplain }: Props = $props();

  let width = $state(0);
  let height = $state(0);
  let passed = $state(0);
  let failed = $state(false);
  const sun = $derived(Math.min(width * 0.07, height * 0.23));
  const cloud = $derived(Math.min(width / 1000, height / 180));

  // The same small numbers for the same tree each time, so the forest does not shift.
  const jitter = (n: number) => {
    const x = Math.sin(n * 127.1) * 43758.5453;
    return x - Math.floor(x);
  };

  // The lights sit above the ground, clear of the fallen cedar.
  const lights = $derived.by(() => {
    const n = Math.min(16, Math.ceil(width / 95));
    return Array.from({ length: n }, (_, i) => ({
      x: width * (i + 0.15 + jitter(i + 7) * 0.7) / n,
      y: height * (0.48 + jitter(i + 24) * 0.31),
      delay: -jitter(i + 42) * 13,
    }));
  });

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
      const size = height * (0.4 + 0.24 * near) * (0.72 + 0.44 * jitter(i));
      const x = ((i + 0.5 + (jitter(i + 50) - 0.5) * 0.9) / count) * width;
      const y = height + 1 - (1 - near) * height * 0.09;
      return { run: i, row, x, y, size, shape: cedar(size, slim, i) };
    });
  });
  const fallen = $derived.by(() => {
    const tree = failed ? trees[passed] : undefined;
    if (!tree) return;
    // Fall toward the middle so even the last tree stays on screen.
    const direction = tree.x < width / 2 ? 1 : -1;
    const center = tree.x + direction * tree.size / 2;
    const bottom = height - tree.y + tree.size * 0.11;
    return { tree, direction, center, bottom };
  });

  const pause = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

  export function clear() {
    failed = false;
    passed = 0;
  }

  /** Color just the schedules that passed. */
  export async function grow(passes: number) {
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) {
      passed = passes;
      return;
    }
    while (passed < passes) {
      passed = Math.min(passed + 2, passes);
      await pause(16);
    }
  }

  /** A single-seed replay moves only the tree that fell. */
  export async function fall() {
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) {
      failed = true;
      return;
    }
    failed = false;
    await pause(260);
    failed = true;
    await pause(700);
  }
</script>

<div
  id="forest"
  class="relative min-h-[clamp(9rem,16vw,13rem)] flex-1 overflow-hidden"
  bind:clientWidth={width}
  bind:clientHeight={height}
>
  <svg class="absolute inset-0" {width} {height} role="img" aria-label={label}>
    <defs>
      <linearGradient id="dusk" x2="0" y2="1">
        <stop stop-color="#4e8584" stop-opacity="0" />
        <stop offset="1" stop-color="#4e8584" stop-opacity=".55" />
      </linearGradient>
      <radialGradient id="firefly">
        <stop stop-color="#fff5bb" />
        <stop offset=".16" stop-color="#ffdf75" />
        <stop offset=".24" stop-color="#ffcf56" stop-opacity=".32" />
        <stop offset="1" stop-color="#ffcf56" stop-opacity="0" />
      </radialGradient>
    </defs>
    <g class="night" fill="#f6dc94">
      <rect width="100%" height="100%" fill="url(#dusk)" />
      <circle cx="84%" cy="31%" r={sun * 1.32} opacity=".045" />
      <circle cx="84%" cy="31%" r={sun * 1.13} opacity=".06" />
      <circle cx="84%" cy="31%" r={sun} />
      <g opacity=".65">
        <circle cx="5%" cy="25%" r="1" />
        <circle cx="23%" cy="9%" r="1.3" />
        <circle cx="32%" cy="26%" r=".8" />
        <circle cx="43%" cy="14%" r="1" />
        <circle cx="61%" cy="20%" r="1.3" />
        <circle cx="68%" cy="7%" r=".9" />
        <circle cx="95%" cy="16%" r="1.1" />
      </g>
    </g>
    <circle cx="84%" cy="31%" r={sun} class="sun fill-ginkgo/60" />
    <g transform="translate({width * 0.84} {height * 0.31}) scale({sun / 48})" class="fill-cedar/70">
      <g class="birds ambient">
        <path class="ambient" d="M-126 -14q7 -1 10 3q2 -5 9 -6q-7 3 -9 10q-3 -5 -10 -7" />
        <path class="ambient" d="M-100 -36q9 -2 13 4q3 -6 12 -7q-9 4 -12 12q-5 -7 -13 -9" />
        <path class="ambient" d="M-76 -8q6 0 9 4q2 -4 7 -4q-5 2 -7 7q-3 -5 -9 -7" />
      </g>
    </g>
    <!-- Long, flat ribbons of cloud above the ridges and across the lower rim of the moon. -->
    <g class="clouds ambient">
      <path
        transform="translate({width * 0.2} {height * 0.17}) scale({cloud})"
        d="M-108 6Q-93 1 -55 1H-7C0 1 0 -3 -7 -3H-70Q-64 -8 -30 -8H45Q79 -8 86 -4H45C38 -4 38 0 45 0H67Q92 0 111 6Z"
      />
      <path
        transform="translate({width * 0.49} {height * 0.24}) scale({cloud})"
        d="M-68 3Q-52 -3 -23 -3H12Q26 -9 47 -5L68 3Z"
      />
      <path
        transform="translate({width * 0.87} {height * 0.4}) scale({cloud})"
        d="M-89 3Q-76 -2 -47 -2H16C21 -2 21 -5 16 -5H-8Q4 -10 42 -10H78L104 -5H57C50 -5 50 -1 57 -1H85L107 3Z"
      />
    </g>
    <!-- Only the ridges stretch to fill the sky. -->
    <svg width="100%" height="100%" viewBox="0 0 1000 200" preserveAspectRatio="none">
      <path
        class="far fill-haze/60"
        d="M0 92L74 74 115 78 186 52 248 77 320 101 391 86 446 94 514 75 612 106 692 99 767 69 828 90 879 104 946 71 1000 83V200H0Z"
      />
      <path
        class="mist ambient"
        d="M-30 109Q24 96 96 100T237 108Q160 117 -30 117Z M228 103Q294 92 356 99T470 103L418 110H285Z M568 111Q627 99 688 102T815 91Q794 106 734 111Z"
      />
      <path
        class="near fill-haze"
        d="M0 125Q110 83 257 127T552 117Q645 76 776 119T1000 97V200H0Z"
      />
    </svg>
    {#each [0, 1, 2, 3] as row (row)}
      <g class="trees row-{row}">
        {#each trees.filter((tree) => tree.row === row && tree !== fallen?.tree) as tree (tree.run)}
          <g transform="translate({tree.x} {tree.y})">
            <path d={tree.shape} class={{ passed: tree.run < passed }} />
          </g>
        {/each}
      </g>
    {/each}
    <g class="night" fill="url(#firefly)">
      {#each lights as light, i (i)}
        <circle
          class="firefly ambient"
          cx={light.x}
          cy={light.y}
          r={i % 3 === 0 ? 10 : 7}
          style:animation-delay="{light.delay}s"
        />
      {/each}
    </g>
    <!-- In front of its neighbors, or it would fall unseen. -->
    {#if fallen}
      <g transform="translate({fallen.tree.x} {fallen.tree.y}) scale({fallen.direction} 1)">
        <path d={fallen.tree.shape} class="failed" />
      </g>
      <line
        x1={fallen.center}
        x2={fallen.center}
        y1={height - fallen.bottom - 32}
        y2={height - fallen.bottom}
        class="stroke-ginkgo stroke-2"
      />
    {/if}
  </svg>
  <button
    type="button"
    id="toggle-motion"
    aria-label="Pause scenery"
    aria-pressed="false"
    class="absolute top-1 left-edge flex size-11 cursor-pointer items-center justify-center rounded-full text-cedar hover:bg-paper/60 motion-reduce:hidden"
  >
    <svg viewBox="0 0 32 32" class="size-8 rounded-full border border-cedar/40 bg-mist/70 fill-current" aria-hidden="true">
      <path class="pause" d="M11 10h3v12h-3zM18 10h3v12h-3z" />
      <path class="play" d="M12 9l11 7-11 7z" />
    </svg>
  </button>
  {#if fallen}
    <button
      type="button"
      id="why"
      aria-controls="race-explanation"
      aria-expanded={expanded}
      {disabled}
      onclick={onexplain}
      style:--center="{fallen.center}px"
      style:--length="{fallen.tree.size}px"
      style:--gap="{fallen.bottom + 32}px"
      class="absolute min-h-11 w-max -translate-x-1/2 cursor-pointer rounded-[3px] border-2 border-ginkgo bg-soil px-3.5 text-base font-bold text-[#f8fbf9] hover:bg-[#173f35] disabled:cursor-progress"
    >
      {expanded ? "Hide explanation" : "Why did it fall?"}
    </button>
  {/if}
</div>

<style>
  .night,
  .play,
  :global(html[data-theme="dark"]) .sun,
  :global(html[data-motion="paused"]) .pause {
    display: none;
  }
  :global(html[data-theme="dark"]) .night,
  :global(html[data-motion="paused"]) .play {
    display: inline;
  }
  .clouds,
  .mist {
    fill: var(--color-paper);
    opacity: 0.52;
  }
  :global(html[data-theme="dark"]) {
    .clouds {
      fill: #668684;
      opacity: 0.46;
    }
    .mist {
      fill: #7aa09a;
      opacity: 0.28;
    }
    .far {
      fill: #30575b;
    }
    .near {
      fill: #24474c;
    }
    .trees {
      fill: color-mix(in srgb, #06191f calc(2 * var(--near)), #406566);
    }
    .row-0 { --tree: #528779; }
    .row-1 { --tree: #66a18c; }
    .row-2 { --tree: #7bb69a; }
    .row-3 { --tree: #9ad4af; }
  }
  #why {
    left: clamp(5.5rem, var(--center), 100% - 5.5rem);
    bottom: var(--gap);
  }
  /* The label, stem and fallen cedar are a single hit target and a single tab stop. */
  #why::after {
    content: "";
    position: absolute;
    left: 50%;
    top: 100%;
    translate: -50%;
    width: max(100%, var(--length));
    height: var(--gap);
  }
  .trees {
    fill: color-mix(in srgb, var(--color-moss) var(--near), var(--color-mist));
  }
  .row-0 {
    --near: 15%;
    --tree: #86ab9c;
  }
  .row-1 {
    --near: 24%;
    --tree: #5c8a79;
  }
  .row-2 {
    --near: 34%;
    --tree: #336657;
  }
  .row-3 {
    --near: 44%;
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
  @keyframes reveal {
    from {
      opacity: 0;
    }
  }
  @keyframes drift {
    from { transform: translateX(-16px); }
    to { transform: translateX(16px); }
  }
  @keyframes glide {
    40% { transform: translate(-9px, 4px); }
    70% { transform: translate(-4px, -3px); }
  }
  @keyframes wings {
    0%, 35%, 38%, 41%, 100% { transform: scaleY(1); }
    36.5%, 39.5% { transform: scaleY(0.3); }
  }
  @keyframes float {
    0%, 100% { opacity: 0.18; transform: translate(-7px, 5px); }
    32% { opacity: 0.96; transform: translate(4px, -9px); }
    68% { opacity: 0.34; transform: translate(9px, -2px); }
    87% { opacity: 0.7; transform: translate(-2px, 1px); }
  }
  @media (prefers-reduced-motion: no-preference) {
    .clouds {
      animation: drift 27s ease-in-out infinite alternate;
    }
    .mist {
      animation: drift 19s ease-in-out infinite alternate-reverse;
    }
    .birds {
      animation: glide 17s ease-in-out infinite;
    }
    .birds path {
      transform-box: fill-box;
      transform-origin: center 75%;
      animation: wings 17s ease-in-out infinite;
    }
    .birds path:nth-child(2) { animation-delay: -1.3s; }
    .birds path:nth-child(3) { animation-delay: 0.8s; }
    .firefly {
      animation: float 13s ease-in-out infinite;
    }
    .firefly:nth-child(even) {
      animation-duration: 9s;
      animation-direction: reverse;
    }
    :global(html[data-motion="paused"]) .ambient {
      animation-play-state: paused;
    }
    #why,
    line {
      animation: reveal 0.2s 0.5s backwards;
    }
  }
  @media (prefers-reduced-motion: reduce) {
    .passed,
    .failed {
      animation: none;
    }
  }
</style>
