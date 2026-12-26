// The search of the pages that `mori doc` writes. `names.js` has every name.

const up = document.documentElement.dataset.up;
const form = document.querySelector("form[role=search]");
const input = form.querySelector("input");
const results = document.querySelector("#results");
const page = document.querySelector("#page");
const most = 60;

// How well a name fits what was typed: lower is better, and null is not at all.
function rank(name, wanted) {
  const whole = name.toLowerCase();
  const last = whole.slice(whole.lastIndexOf(".") + 1);
  if (whole === wanted || last === wanted) return 0;
  if (last.startsWith(wanted)) return 1;
  if (whole.startsWith(wanted)) return 2;
  if (whole.includes(wanted)) return 3;
  return null;
}

function find(wanted) {
  return window.mori_names
    .map((row) => ({ row, rank: rank(row[0], wanted) }))
    .filter((found) => found.rank !== null)
    .sort((a, b) => a.rank - b.rank || a.row[0].length - b.row[0].length);
}

function element(name, text, ...children) {
  const made = document.createElement(name);
  if (text) made.textContent = text;
  made.append(...children);
  return made;
}

function item([name, kind, module, address, summary]) {
  const link = element("a", "", element("code", name));
  link.href = up + address;
  link.addEventListener("click", clear);
  const li = element("li", "", link, element("small", `${kind} in ${module}`));
  if (summary) li.append(element("span", summary));
  return li;
}

function show() {
  const wanted = input.value.trim().toLowerCase();
  results.hidden = wanted === "";
  page.hidden = wanted !== "";
  if (wanted === "") return;
  const found = find(wanted);
  const count = found.length === 1 ? "1 name" : `${found.length} names`;
  const title = found.length === 0 ? `No name has “${wanted}” in it.` : count;
  results.replaceChildren(
    element("h1", title),
    element("ol", "", ...found.slice(0, most).map(({ row }) => item(row))),
  );
  if (found.length > most) results.append(element("p", `The first ${most} are shown.`));
}

function clear() {
  input.value = "";
  show();
}

form.hidden = false;
input.addEventListener("input", show);
form.addEventListener("submit", (event) => {
  event.preventDefault();
  results.querySelector("a")?.click();
});
document.addEventListener("keydown", (event) => {
  if (event.key === "Escape" && input.value) clear();
  const plain = !event.ctrlKey && !event.metaKey && !event.altKey;
  if (event.key === "/" && plain && document.activeElement !== input) {
    event.preventDefault();
    input.focus();
  }
});
show();
