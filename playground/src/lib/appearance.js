// @ts-check
// Run before the first paint, including on pages with no Svelte components.
(() => {
  const root = document.documentElement;
  const system = matchMedia("(prefers-color-scheme: dark)");
  let preference = "";
  let paused = false;

  function apply() {
    const dark = preference ? preference === "dark" : system.matches;
    root.dataset["theme"] = dark ? "dark" : "light";
    root.dataset["motion"] = paused ? "paused" : "running";
    const theme = document.getElementById("toggle-theme");
    const motion = document.getElementById("toggle-motion");
    if (theme) {
      theme.setAttribute("aria-pressed", String(dark));
      theme.title = dark ? "Switch to light mode" : "Switch to dark mode";
    }
    if (motion) {
      motion.setAttribute("aria-pressed", String(paused));
      motion.title = paused ? "Resume scenery" : "Pause scenery";
    }
  }

  function restore() {
    try {
      const saved = localStorage.getItem("mori-theme");
      preference = saved === "dark" || saved === "light" ? saved : "";
      paused = localStorage.getItem("mori-motion") === "paused";
    } catch {
      // The controls still work for this page when storage is blocked.
    }
    apply();
  }

  restore();
  system.addEventListener("change", apply);
  addEventListener("storage", (event) => {
    if (event.key === null || event.key === "mori-theme" || event.key === "mori-motion") restore();
  });
  addEventListener("pageshow", (event) => {
    if (event.persisted) restore();
  });
  document.addEventListener("DOMContentLoaded", () => {
    apply();
    document.getElementById("toggle-theme")?.addEventListener("click", () => {
      preference = root.dataset["theme"] === "dark" ? "light" : "dark";
      apply();
      try {
        localStorage.setItem("mori-theme", preference);
      } catch {}
    });
    document.getElementById("toggle-motion")?.addEventListener("click", () => {
      paused = !paused;
      apply();
      try {
        localStorage.setItem("mori-motion", paused ? "paused" : "running");
      } catch {}
    });
  });
})();
