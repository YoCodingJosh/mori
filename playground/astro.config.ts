import svelte from "@astrojs/svelte";
import tailwindcss from "@tailwindcss/vite";
import { defineConfig } from "astro/config";

export default defineConfig({
  site: "https://mori-lang.org",
  integrations: [svelte()],
  // play.html, not play/index.html, so that /play needs no redirect.
  build: { format: "file" },
  // As HTML, where a line break between words is a space. Astro's default drops some.
  compressHTML: true,
  // Each page allows only the scripts and styles it was built with. What a page cannot say for
  // itself is in public/_headers.
  security: {
    csp: { directives: ["default-src 'self'", "img-src 'self' data:"] },
  },
  // The site colors its own code (src/lib/highlight.ts), and Astro's way needs inline styles.
  markdown: { syntaxHighlight: false },
  vite: { plugins: [tailwindcss()] },
});
