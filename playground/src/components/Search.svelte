<!-- @component Finds a name in the standard library. Its names are fetched when it is first used. -->
<script lang="ts">
  import type { Name } from "../lib/reference.ts";

  const most = 12;
  let names: Name[] | undefined = $state();
  let failed = $state(false);
  let typed = $state("");
  let input: HTMLInputElement;

  const wanted = $derived(typed.trim().toLowerCase());
  const found = $derived(wanted === "" || !names ? [] : find(names, wanted));

  async function load() {
    if (names) return;
    try {
      const response = await fetch("/docs/std/names.json");
      if (!response.ok) throw new Error(response.statusText);
      names = await response.json();
      failed = false;
    } catch {
      failed = true;
    }
  }

  // Lower is better, and null is not at all.
  function rank(name: string, wanted: string) {
    const whole = name.toLowerCase();
    const last = whole.slice(whole.lastIndexOf(".") + 1);
    if (whole === wanted || last === wanted) return 0;
    if (last.startsWith(wanted)) return 1;
    if (whole.startsWith(wanted)) return 2;
    return whole.includes(wanted) ? 3 : null;
  }

  function find(names: Name[], wanted: string) {
    return names
      .flatMap((name) => {
        const at = rank(name[0], wanted);
        return at === null ? [] : [{ name, at }];
      })
      .sort((a, b) => a.at - b.at || a.name[0].length - b.name[0].length)
      .map(({ name }) => name);
  }

  const clear = () => (typed = "");

  function onkeydown({ key }: KeyboardEvent) {
    const first = found[0];
    if (key === "Escape") clear();
    if (key === "Enter" && first) {
      location.assign(first[3]);
      clear();
    }
  }

  // As on many reference sites, `/` starts a search.
  function onslash(event: KeyboardEvent) {
    const plain = !event.ctrlKey && !event.metaKey && !event.altKey;
    if (event.key !== "/" || !plain || document.activeElement === input) return;
    event.preventDefault();
    input.focus();
  }
</script>

<svelte:window onkeydown={onslash} />

<search>
  <input
    bind:this={input}
    bind:value={typed}
    type="search"
    placeholder="Search names"
    aria-label="Search the standard library"
    autocomplete="off"
    spellcheck="false"
    onfocus={load}
    oninput={load}
    {onkeydown}
    class="w-full rounded-[3px] border-[1.5px] border-moss bg-paper px-3 py-1.5 text-base placeholder:text-moss"
  />
  {#if wanted !== "" && (names || failed)}
    <p class="mt-3 text-base" role="status">
      {#if failed}
        The names did not load. Type again to retry.
      {:else if found.length === 0}
        No name has “{typed.trim()}” in it.
      {:else}
        {found.length === 1 ? "1 name" : `${found.length} names`}{found.length > most ? `, the best ${most} here` : ""}
      {/if}
    </p>
    <ul class="mt-2 space-y-2 border-b border-haze pb-5 text-base/snug">
      {#each found.slice(0, most) as [name, kind, module, address] (kind + address + name)}
        <li>
          <a href={address} onclick={clear} class="font-mono text-[0.95rem] wrap-anywhere">{name}</a>
          <span class="block text-sm text-moss">{kind} in {module}</span>
        </li>
      {/each}
    </ul>
  {/if}
</search>
