// How Mori's worker is asked, stopped and replaced while it loads, with a worker that does as it is told.

import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import { Mori } from "../src/lib/mori.ts";

let workers;

globalThis.Worker = class {
  asked = [];
  ended = false;
  constructor() {
    workers.push(this);
  }
  postMessage(request) {
    this.asked.push(request.op);
  }
  terminate() {
    this.ended = true;
  }
  say(data) {
    this.onmessage({ data });
  }
};

beforeEach(() => {
  workers = [];
});

const turn = () => new Promise((resolve) => setImmediate(resolve));

/** What `promise` gives, or "waiting" if it has not settled. */
const now = async (promise) => {
  await turn();
  return Promise.race([promise, Promise.resolve("waiting")]);
};

test("a request stopped while Mori loads is answered at once, and the next one runs", async () => {
  const mori = new Mori();
  const ready = mori.ready;
  const first = mori.ask({ op: "check" });
  mori.stop();
  assert.deepEqual(await now(first), { stopped: "user" });
  assert.ok(workers[0].ended);

  const second = mori.ask({ op: "run" });
  assert.equal(await now(second), "waiting");
  workers[1].say({ type: "ready" });
  await ready;
  await turn();
  assert.deepEqual(workers.map((w) => w.asked), [[], ["run"]]);
  workers[1].say({ type: "answer", answer: { exit: 0 } });
  assert.deepEqual(await now(second), { exit: 0 });
});

test("each of several requests made while Mori loads is answered, and only the last runs", async () => {
  const mori = new Mori();
  const asked = ["check", "format", "run"].map((op) => mori.ask({ op }));
  assert.deepEqual(await now(asked[0]), { stopped: "user" });
  assert.deepEqual(await now(asked[1]), { stopped: "user" });
  const last = workers.at(-1);
  last.say({ type: "ready" });
  await turn();
  assert.deepEqual(last.asked, ["run"]);
  last.say({ type: "answer", answer: { exit: 0 } });
  assert.deepEqual(await now(asked[2]), { exit: 0 });
});

test("a request fails when Mori does not load", async () => {
  const mori = new Mori();
  const waiting = mori.ask({ op: "check" });
  workers[0].say({ type: "broken", message: "no" });
  assert.deepEqual(await now(waiting), { failed: "no" });
  assert.deepEqual(await now(mori.ask({ op: "check" })), { failed: "no" });
});
