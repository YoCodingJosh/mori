// Check the files Cloudflare receives, including the licenses of the browser dependencies.
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { test } from "node:test";

const read = (path) => readFileSync(new URL("../" + path, import.meta.url), "utf8");
const licenses = read("dist/licenses.html");

test("both the site and the playground lead to the licenses", () => {
  assert.match(read("dist/index.html"), /<footer\b[^]*?href="\/licenses"/);
  assert.match(read("dist/play.html"), /<a href="\/licenses" target="_blank"/);
  assert.match(licenses, /© 2026 Josh Kennedy/);
});

test("the site ships the license texts it links to", () => {
  const notice = (name) => {
    const path = "/mori/licenses/" + name + ".txt";
    assert.ok(licenses.includes(`href="${path}"`), path);
    return read("dist" + path);
  };
  assert.equal(notice("mori"), read("../LICENSE"));
  assert.equal(notice("svelte"), read("node_modules/svelte/LICENSE.md"));
  assert.equal(notice("astro"), read("node_modules/astro/LICENSE"));
  assert.equal(notice("astro"), read("node_modules/@astrojs/svelte-renderer/LICENSE"));
  assert.equal(notice("tailwindcss"), read("node_modules/tailwindcss/LICENSE"));
  assert.equal(notice("zarith"), read("../tools/release/zarith-LICENSE"));
  assert.match(notice("yojson"), /Martin Jambon[^]*POSSIBILITY OF SUCH DAMAGE/);
  for (const name of ["ocaml", "js_of_ocaml"]) {
    assert.match(notice(name), /special exception[^]*Version 2\.1, February 1999[^]*END OF TERMS AND CONDITIONS/);
  }
  const fonts = readdirSync(new URL("../public/fonts/", import.meta.url)).filter((f) => f.endsWith("-OFL.txt"));
  assert.equal(fonts.length, 3);
  for (const font of fonts) {
    assert.ok(licenses.includes(`href="/fonts/${font}"`), font);
    assert.equal(read("dist/fonts/" + font), read("public/fonts/" + font));
  }
});
