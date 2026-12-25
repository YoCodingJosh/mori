// Mori in VS Code. The language server, `mori lsp`, does the work; this starts it, and says what
// to do when it cannot.

import * as vscode from "vscode";
import { LanguageClient, RevealOutputChannelOn } from "vscode-languageclient/node";

let client: LanguageClient | undefined;

// Starts and stops wait for each other, so that a restart never leaves two servers.
let last: Promise<void> = Promise.resolve();
const inTurn = (step: () => Promise<void>) => (last = last.then(step, step));

async function start() {
  const command = vscode.workspace.getConfiguration("mori").get("path", "mori");
  const next = new LanguageClient(
    "mori",
    "Mori",
    { command, args: ["lsp"] },
    {
      documentSelector: [
        { scheme: "file", language: "mori" },
        { scheme: "untitled", language: "mori" },
        { scheme: "file", pattern: "**/mori.toml" },
      ],
      synchronize: { fileEvents: vscode.workspace.createFileSystemWatcher("**/{*.mori,mori.toml,mori.lock}") },
      revealOutputChannelOn: RevealOutputChannelOn.Never,
    },
  );
  try {
    await next.start();
    client = next;
  } catch (error) {
    next.error(`\`${command} lsp\` did not start`, error, false);
    void explain(command);
  }
}

async function stop() {
  const running = client;
  client = undefined;
  await running?.dispose();
}

async function explain(command: string) {
  const settings = "Open Settings";
  const chosen = await vscode.window.showErrorMessage(
    `Mori's language server did not start: \`${command} lsp\` failed. ` +
      "Install Mori, or set `mori.path` to where it is.",
    settings,
  );
  if (chosen === settings)
    await vscode.commands.executeCommand("workbench.action.openSettings", "mori.path");
}

const restart = () =>
  inTurn(async () => {
    await stop();
    await start();
  });

export async function activate(context: vscode.ExtensionContext) {
  context.subscriptions.push(
    vscode.commands.registerCommand("mori.restart", restart),
    vscode.workspace.onDidChangeConfiguration((change) => {
      if (change.affectsConfiguration("mori.path")) void restart();
    }),
  );
  await inTurn(start);
}

export const deactivate = () => inTurn(stop);
