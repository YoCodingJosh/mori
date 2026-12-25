// Where text is on the screen. A textarea does not say where its letters are, but the colored copy
// behind it does, since the two coincide (Editor.svelte).

/** A line's top and bottom in the window, and how far along it a place is. */
export interface Anchor {
  x: number;
  top: number;
  bottom: number;
}

/** The copy's `start` to `end`, which are on one line, as a box in the window. */
function boxOf(copy: HTMLElement, start: number, end: number) {
  const range = document.createRange();
  const walker = document.createTreeWalker(copy, NodeFilter.SHOW_TEXT);
  let before = 0;
  let started = false;
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const { length } = node as Text;
    if (!started && start <= before + length) {
      range.setStart(node, start - before);
      started = true;
    }
    if (started && end <= before + length) {
      range.setEnd(node, end - before);
      break;
    }
    before += length;
  }
  return range.getBoundingClientRect();
}

function linesOf(copy: HTMLElement) {
  const style = getComputedStyle(copy);
  const { left, top } = copy.getBoundingClientRect();
  return { left, top: top + parseFloat(style.paddingTop), height: parseFloat(style.lineHeight) };
}

/** Where the position `at` in `text` is on the screen. */
export function anchorOf(copy: HTMLElement, text: string, at: number): Anchor {
  const lines = linesOf(copy);
  const before = text.slice(0, at).split("\n");
  const column = before.at(-1)?.length ?? 0;
  const top = lines.top + (before.length - 1) * lines.height;
  const x = column === 0 ? lines.left : boxOf(copy, at - column, at).right;
  return { x, top, bottom: top + lines.height };
}

/** The position in `text` of the character at a point of the window, or `null` past its lines. */
export function positionAt(copy: HTMLElement, text: string, x: number, y: number) {
  const { left, top, height } = linesOf(copy);
  const all = text.split("\n");
  const row = Math.floor((y - top) / height);
  const line = all[row];
  if (line === undefined || x < left) return null;
  const start = all.slice(0, row).reduce((sum, { length }) => sum + length + 1, 0);
  // The first character that ends past the point.
  let low = 0;
  let high = line.length;
  while (low < high) {
    const middle = (low + high) >> 1;
    if (boxOf(copy, start, start + middle + 1).right > x) high = middle;
    else low = middle + 1;
  }
  return low < line.length ? start + low : null;
}
