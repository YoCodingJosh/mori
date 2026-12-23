// What the interpreter asks of the system that WebAssembly's runtime leaves out.

//Provides: mori_sleep
// Blocks this thread for `seconds`. The interpreter runs in a worker, so the page stays live.
// Waiting on shared memory costs nothing, but a page has it only when it is cross-origin
// isolated; without it, this spins.
function mori_sleep(seconds) {
  const until = performance.now() + seconds * 1000;
  if (typeof SharedArrayBuffer !== "undefined") {
    const never = new Int32Array(new SharedArrayBuffer(4));
    Atomics.wait(never, 0, 0, seconds * 1000);
  }
  while (performance.now() < until);
}
