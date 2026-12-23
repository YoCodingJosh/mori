// mori-lang.org: the files in _build/site, with no server code.

import { defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "mori-lang",
    compatibilityDate: "2026-12-23",
    assets: { notFoundHandling: "404-page" },
    domains: ["mori-lang.org"],
  },
});
