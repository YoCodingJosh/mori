// Runs editor.js inside a VS Code of its own: no settings, extensions or windows of yours.
//
//   CODE=/usr/share/code/code MORI=/path/to/mori npm run test:editor
//
// CODE is VS Code's program, not the `code` script, which ends before the editor does. Linux
// needs xvfb-run, whose display keeps the window off your screen.

import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const here = (path) => fileURLToPath(new URL(path, import.meta.url));
const own = mkdtempSync(join(tmpdir(), "mori-vscode-"));
const passed = join(own, "passed");
const linux = process.platform === "linux";
const { ELECTRON_RUN_AS_NODE, VSCODE_IPC_HOOK_CLI, WAYLAND_DISPLAY, ...env } = process.env;

const code = process.env.CODE ?? "/usr/share/code/code";
const { status, error } = spawnSync(
  linux ? "xvfb-run" : code,
  [
    ...(linux ? ["-a", code, "--ozone-platform=x11"] : []),
    "--new-window",
    "--skip-welcome",
    "--skip-release-notes",
    "--disable-workspace-trust",
    "--disable-telemetry",
    "--disable-updates",
    "--disable-extensions",
    "--disable-gpu",
    `--user-data-dir=${join(own, "data")}`,
    `--extensions-dir=${join(own, "extensions")}`,
    `--extensionDevelopmentPath=${here("../..")}`,
    `--extensionTestsPath=${here("editor.js")}`,
  ],
  {
    env: {
      ...env,
      MORI: process.env.MORI ?? here("../../../../_build/default/bin/main.exe"),
      PASSED: passed,
    },
    stdio: "inherit",
    timeout: 90_000,
  },
);
const ok = status === 0 && existsSync(passed);
rmSync(own, { recursive: true, force: true });
if (error) throw error;
console.log(ok ? "the editor test passed" : `the editor test failed (${status})`);
process.exitCode = ok ? 0 : 1;
