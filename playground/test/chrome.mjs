// A page in a headless Chrome, driven over its DevTools protocol with what Node has built in,
// so the playground's tests install nothing. `CHROME` names the browser.

import { spawn } from "node:child_process";
import { createReadStream, existsSync, mkdtempSync, readFileSync, rmSync, statSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { extname, join, normalize } from "node:path";

const types = {
  ".css": "text/css",
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript",
  ".png": "image/png",
  ".svg": "image/svg+xml",
  ".wasm": "application/wasm",
  ".woff2": "font/woff2",
};

// The site's `_headers`, read as its host does: every block whose path matches adds its headers,
// and one that is given twice is sent twice. So the tests run under the site's policy.
function siteHeaders(root) {
  const blocks = readFileSync(join(root, "_headers"), "utf8").trim().split(/\n\n+/);
  const rules = blocks.map((block) => {
    const [path, ...headers] = block.split("\n");
    return { prefix: path.replace(/\*$/, ""), headers: headers.map((line) => line.trim().split(/: (.*)/, 2)) };
  });
  return (path) => {
    const sent = {};
    for (const { prefix, headers } of rules) {
      if (!path.startsWith(prefix)) continue;
      for (const [name, value] of headers) sent[name] = [...(sent[name] ?? []), value];
    }
    return sent;
  };
}

/** Serves the files in `root`, but for those under `missing`, on a port the system picks, and gives the server. */
export async function serve(root, missing) {
  const headersFor = siteHeaders(root);
  const server = createServer((request, response) => {
    const path = normalize(decodeURIComponent(new URL(request.url, "http://localhost").pathname));
    // As the site's host does, /play is play.html.
    const named = join(root, path.endsWith("/") ? path + "index.html" : path);
    const file = extname(named) === "" ? named + ".html" : named;
    if ((missing && path.startsWith(missing)) || !existsSync(file) || !statSync(file).isFile()) {
      response.writeHead(404).end();
      return;
    }
    response.writeHead(200, { ...headersFor(path), "content-type": types[extname(file)] ?? "text/plain" });
    createReadStream(file).pipe(response);
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  return server;
}

/** Starts Chrome with a profile of its own. */
export async function launch() {
  const profile = mkdtempSync(join(tmpdir(), "mori-playground-"));
  const chrome = spawn(
    process.env.CHROME ?? "google-chrome",
    [
      "--headless=new",
      "--no-first-run",
      // Linux's scrollbars take 15px from the page, so a 320px phone would be 305px wide.
      "--hide-scrollbars",
      "--remote-debugging-port=0",
      `--user-data-dir=${profile}`,
    ],
    { stdio: ["ignore", "ignore", "pipe"] },
  );
  const address = await new Promise((resolve, reject) => {
    let said = "";
    chrome.on("error", reject);
    chrome.on("exit", () => reject(new Error("Chrome ended before it listened:\n" + said)));
    chrome.stderr.on("data", (chunk) => {
      said += chunk;
      const found = /DevTools listening on ws:\/\/([^/]+)/.exec(said);
      if (found) resolve(found[1]);
    });
  });
  const close = async () => {
    const ended = new Promise((resolve) => chrome.once("exit", resolve));
    chrome.kill();
    await ended;
    rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
  };
  return { address, close };
}

/** Opens `url` in a new tab, and gives a function that evaluates JavaScript in it. */
export async function open({ address }, url, viewport) {
  const made = await fetch(`http://${address}/json/new?${encodeURIComponent(url)}`, {
    method: "PUT",
  });
  const socket = new WebSocket((await made.json()).webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    socket.onopen = resolve;
    socket.onerror = reject;
  });
  const waiting = new Map();
  let last = 0;
  socket.onmessage = ({ data }) => {
    const { id, result, error } = JSON.parse(data);
    waiting.get(id)?.(error ? { exceptionDetails: { text: error.message } } : result);
    waiting.delete(id);
  };
  const send = (method, params) =>
    new Promise((resolve) => {
      waiting.set(++last, resolve);
      socket.send(JSON.stringify({ id: last, method, params }));
    });
  if (viewport) {
    const { media, ...size } = viewport;
    if (media) {
      const features = Object.entries(media).map(([name, value]) => ({ name, value }));
      await send("Emulation.setEmulatedMedia", { features });
    }
    await send("Emulation.setDeviceMetricsOverride", { ...size, deviceScaleFactor: 1, mobile: false });
  }
  const evaluate = async (expression) => {
    const { result, exceptionDetails } = await send("Runtime.evaluate", {
      expression,
      awaitPromise: true,
      returnByValue: true,
    });
    if (exceptionDetails) {
      throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
    }
    return result.value;
  };
  // A new tab is blank until its page arrives.
  const loaded = 'location.href !== "about:blank" && document.readyState === "complete"';
  while (!(await evaluate(loaded).catch(() => false))) {
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  return evaluate;
}
