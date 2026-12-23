<script lang="ts">
  import type { HTMLButtonAttributes } from "svelte/elements";

  interface Props extends HTMLButtonAttributes {
    /** `primary` is the one to press, and `plain` looks like a link. */
    look?: "primary" | "outline" | "plain";
    small?: boolean;
  }
  const { look = "outline", small = false, children, ...rest }: Props = $props();

  const looks = {
    primary: "border-[1.5px] border-ginkgo bg-ginkgo text-soil hover:bg-[#ffd04a]",
    outline: "border-[1.5px] border-current hover:bg-current/12",
    plain: "text-left underline decoration-1 underline-offset-[0.2em]",
  };
  const size = $derived(look === "plain" ? "" : small ? "px-3.5 py-1.5" : "px-4 py-2");
</script>

<button
  {...rest}
  class="cursor-pointer rounded-[3px] text-base/[1.4] font-bold disabled:cursor-progress {looks[look]} {size}"
>
  {@render children?.()}
</button>
