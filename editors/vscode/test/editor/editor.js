// What a reader sees in VS Code, through its own API.

const assert = require("node:assert/strict");
const { mkdtemp, rm, writeFile } = require("node:fs/promises");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const vscode = require("vscode");

async function until(what, probe) {
  for (const end = Date.now() + 15_000; Date.now() < end; ) {
    const found = await probe();
    if (found) return found;
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  throw new Error(`waited too long for ${what}`);
}

const source = `/// Adds one.
fn bump(_ n: Int) -> Int { n + 1 }

let email = /(?<user>[a-z]+)/
if let Some(m) = email.find("ada") {
  print(m.usr)
}
print("#{bump(1)}")
`;

exports.run = async function () {
  const dir = await mkdtemp(join(tmpdir(), "mori-files-"));
  try {
    const run = vscode.commands.executeCommand;
    // Nothing is at this path, so the server cannot start, and the extension must survive it.
    const settings = vscode.workspace.getConfiguration("mori");
    await settings.update("path", "/nowhere/mori", vscode.ConfigurationTarget.Global);
    const file = vscode.Uri.file(join(dir, "main.mori"));
    await writeFile(file.fsPath, source);
    const document = await vscode.workspace.openTextDocument(file);
    assert.equal(document.languageId, "mori");
    const editor = await vscode.window.showTextDocument(document);
    await vscode.extensions.getExtension("yocodingjosh.mori").activate();
    // Setting the right path starts it again.
    await settings.update("path", process.env.MORI, vscode.ConfigurationTarget.Global);

    const problems = () => vscode.languages.getDiagnostics(file);
    const [problem] = await until("a diagnostic", () => problems().length && problems());
    assert.equal(problem.code.value, "E0050");
    assert.equal(problem.range.start.line, 5);

    const actions = await run("vscode.executeCodeActionProvider", file, problem.range, "quickfix");
    const fix = actions.find((a) => a.title === "use `user`");
    await vscode.workspace.applyEdit(fix.edit);
    assert.match(document.getText(), /print\(m\.user\)/);
    await until("the fix to clear it", () => problems().length === 0);

    const use = document.positionAt(document.getText().lastIndexOf("bump") + 1);
    const [hover] = await run("vscode.executeHoverProvider", file, use);
    assert.match(hover.contents[0].value, /fn bump\(_ n: Int\) -> Int[^]*Adds one\./);
    const [place] = await run("vscode.executeDefinitionProvider", file, use);
    assert.equal((place.targetRange ?? place.range).start.line, 1);

    const outline = await run("vscode.executeDocumentSymbolProvider", file);
    assert.ok(outline.some((s) => s.name === "bump"));

    // Half-typed code, as completion always sees it.
    const end = () => document.lineAt(document.lineCount - 1).range.end;
    await editor.edit((edit) => edit.insert(end(), 'let n = "x".'));
    const list = await run("vscode.executeCompletionItemProvider", file, end());
    const names = list.items.map((i) => i.label.label ?? i.label);
    assert.ok(names.includes("length"), names.join());
    await editor.edit((edit) => edit.insert(end(), "length()\nlet m = bump("));
    const help = await run("vscode.executeSignatureHelpProvider", file, end(), "(");
    assert.equal(help.signatures[0].label, "fn bump(_ n: Int) -> Int");
    await editor.edit((edit) => edit.insert(end(), "2)\n"));

    await editor.edit((edit) => edit.insert(end(), "let   z=1\n"));
    await run("editor.action.formatDocument");
    assert.match(document.getText(), /\nlet z = 1\n/);
    await document.save();

    // A rename that reaches a file that is not open.
    const other = vscode.Uri.file(join(dir, "other.mori"));
    await writeFile(join(dir, "shelf.mori"), "module Shelf\n\npub fn width() -> Int { 2 }\n");
    await writeFile(other.fsPath, "import shelf.{width}\nprint(\"#{width()}\")\n");
    await vscode.window.showTextDocument(await vscode.workspace.openTextDocument(other));
    const at = new vscode.Position(1, 10);
    const uses = await run("vscode.executeReferenceProvider", other, at);
    assert.equal(uses.length, 3);
    const renaming = await run("vscode.executeDocumentRenameProvider", other, at, "breadth");
    assert.equal(renaming.size, 2);
    await vscode.workspace.applyEdit(renaming);
    const shelf = await vscode.workspace.openTextDocument(join(dir, "shelf.mori"));
    assert.match(shelf.getText(), /pub fn breadth\(\)/);
    await vscode.workspace.saveAll();
    await assert.rejects(run("vscode.executeDocumentRenameProvider", other, new vscode.Position(1, 1), "say"));

    // Compile-time code that never ends is stopped, and says so where it is.
    const slow = vscode.Uri.file(join(dir, "slow.mori"));
    await writeFile(slow.fsPath, "fn spin(_ n: Int) -> Int { spin(n % 9 + 1) }\nconst a = spin(1)\n");
    await vscode.window.showTextDocument(await vscode.workspace.openTextDocument(slow));
    const stuck = () => vscode.languages.getDiagnostics(slow);
    const [warning] = await until("a warning", () => stuck().length && stuck());
    assert.equal(warning.code.value, "W0006");
    assert.equal(warning.severity, vscode.DiagnosticSeverity.Warning);
    assert.equal(warning.range.start.line, 1);

    // A project's `mori.toml`, whose mistakes show before it is opened, and are fixed in it.
    const manifest = vscode.Uri.file(join(dir, "mori.toml"));
    await writeFile(manifest.fsPath, '[package]\nname = "shelf"\nversoin = "1.0.0"\n');
    await vscode.window.showTextDocument(await vscode.workspace.openTextDocument(manifest));
    const wrong = () => vscode.languages.getDiagnostics(manifest);
    const [mistake] = await until("a mistake in mori.toml", () => wrong().length && wrong());
    assert.equal(mistake.code.value, "E0123");
    const [named] = await run("vscode.executeCodeActionProvider", manifest, mistake.range, "quickfix");
    await vscode.workspace.applyEdit(named.edit);
    await until("the fix to clear it", () => wrong().length === 0);
    await vscode.workspace.saveAll();

    await run("mori.restart");
    const again = await run("vscode.executeHoverProvider", file, use);
    assert.equal(again.length, 1);
    await writeFile(process.env.PASSED, "");
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
};
