// A tree for each run of a simulated test. Trees not run yet stand pale in the mist, a run that
// passed is a cedar in full color, and the one that failed has turned like a ginkgo and fallen.

const svg = (name, attributes) => {
  const element = document.createElementNS("http://www.w3.org/2000/svg", name);
  for (const [key, value] of Object.entries(attributes)) element.setAttribute(key, value);
  return element;
};

// The same small numbers for the same tree each time, so the forest does not shift.
const jitter = (n) => {
  const x = Math.sin(n * 127.1) * 43758.5453;
  return x - Math.floor(x);
};

// A cedar of height `h` standing at (0, 0), drawn as the logo's trees are.
function cedar(h, slim, n) {
  const w = h * slim * (0.25 + 0.09 * jitter(n + 7));
  const tiers = [
    [0, 0.32, 0.42],
    [0.16, 0.52, 0.64],
    [0.34, 0.72, 0.84],
    [0.52, 0.95, 1],
  ];
  const trunk = w * 0.07;
  return (
    tiers
      .map(([top, bottom, width]) => {
        const lean = (jitter(n + bottom) - 0.5) * w * 0.12;
        return `M0 ${-h * (1 - top)}L${(w * width) / 2 + lean} ${-h * (1 - bottom)}H${(-w * width) / 2 + lean}Z`;
      })
      .join("") + `M${-trunk} ${-h * 0.2}H${trunk}V0H${-trunk}Z`
  );
}

const ROWS = [3, 0, 2, 1];

export class Forest {
  #figure;
  #count;
  #trees = [];

  /** Plants `count` trees in `figure`, a labelled element with a size of its own. */
  constructor(figure, count) {
    this.#figure = figure;
    this.#count = count;
    this.#plant();
    new ResizeObserver(() => this.#plant()).observe(figure);
  }

  #plant() {
    const { clientWidth: width, clientHeight: height } = this.#figure;
    if (this.#trees.length > 0 && this.width === width) return;
    this.width = width;
    const states = this.#trees.map((tree) => tree.getAttribute("class"));
    // A narrow page stands the same hundred closer, so each is slimmer.
    const slim = Math.min(1, Math.max(0.4, width / 1200));
    const ground = svg("svg", { width, height, "aria-hidden": "true" });
    const rows = ROWS.map((_, depth) => ground.appendChild(svg("g", { "data-depth": depth })));
    this.#trees = Array.from({ length: this.#count }, (_, i) => {
      const depth = ROWS[i % ROWS.length];
      const near = depth / (ROWS.length - 1);
      const size = height * (0.5 + 0.3 * near) * (0.72 + 0.44 * jitter(i));
      const x = ((i + 0.5 + (jitter(i + 50) - 0.5) * 0.9) / this.#count) * width;
      const y = height + 1 - (1 - near) * height * 0.09;
      const place = svg("g", { transform: `translate(${x} ${y})` });
      const tree = svg("path", { d: cedar(size, slim, i), class: states[i] ?? "" });
      place.append(tree);
      rows[depth].append(place);
      return tree;
    });
    this.#figure.querySelector("svg")?.remove();
    this.#figure.prepend(ground);
  }

  /** Every tree back to not run. */
  clear() {
    for (const tree of this.#trees) tree.setAttribute("class", "");
  }

  /** Grows the runs that passed, then fells the next one if `failed`. Resolves when it is done. */
  async show({ passed, failed }) {
    this.clear();
    const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
    const pause = (ms) => new Promise((resolve) => setTimeout(resolve, still ? 0 : ms));
    for (let i = 0; i < passed; i++) {
      this.#trees[i].setAttribute("class", "passed");
      if (i % 2) await pause(16);
    }
    if (failed) {
      await pause(260);
      const tree = this.#trees[passed];
      // In front of its neighbors, or it would fall unseen.
      tree.closest("svg").append(tree.parentNode);
      tree.getBoundingClientRect();
      tree.setAttribute("class", "failed");
      await pause(700);
    }
  }
}
