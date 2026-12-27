# Mori in your editor

`mori lsp` is Mori's language server. As you type, it completes names, shows what a call takes,
and gives the errors of `mori check` with their fixes. It also renames across files,
finds references and definitions, shows types and docs, formats, and outlines a file. In a project,
it also shows mistakes in `mori.toml`, with their fixes.

A constant or `comptime` call that takes more than half a second gets a warning, W0006, since an
editor cannot wait for it. `mori check` gives it longer.

Install [Mori](https://github.com/YoCodingJosh/mori) first. Either put `mori` on your `PATH`, or
give your editor its full path. A build leaves it at `_build/default/bin/main.exe`.

## VS Code

The extension is not in the marketplace yet. In this directory, with Node.js 22 or later:

```sh
npm ci
npm run package
code --install-extension mori.vsix
```

If `mori` is not on your `PATH`, set `mori.path`. After you rebuild Mori, run **Mori: Restart
Language Server**.

A `.mori` file has Mori's trees as its icon, unless your file icon theme has one of its own for it or
hides such icons.

To format each file when you save it, add this to your settings:

```json
"[mori]": { "editor.formatOnSave": true }
```

## Neovim

Neovim 0.11 or later needs no plugin. Put this in `init.lua`:

```lua
vim.filetype.add({ extension = { mori = "mori" } })
vim.lsp.config("mori", {
  cmd = { "mori", "lsp" },
  filetypes = { "mori", "toml" },
  -- Of the TOML files, only `mori.toml` is Mori's.
  root_dir = function(buffer, start)
    local path = vim.api.nvim_buf_get_name(buffer)
    if vim.bo[buffer].filetype == "mori" or vim.fs.basename(path) == "mori.toml" then
      start(vim.fs.root(buffer, "mori.toml") or vim.fs.dirname(path))
    end
  end,
})
vim.lsp.enable("mori")
```

`CTRL-X CTRL-O` completes a name, `K` shows a type, `grr` finds references, `grn` renames, `gra`
offers fixes, `gO` lists what the file declares and `CTRL-]` goes to a definition. `:lua
vim.lsp.buf.format()` formats. The colors come from
[a tree-sitter grammar](../tree-sitter-mori/README.md), which takes a few commands to install.

## Working on the extension

`mori lsp` does the work, so there is little here: `src/extension.ts` starts it, and
`syntaxes/mori.tmLanguage.json` has the colors.

- `npm run check` checks the types and `npm run build` makes `dist/`.
- `npm test` checks the colors, and that every keyword of Mori's lexer has one.
- `npm run test:editor` uses a VS Code of its own to try a build of Mori. CI does not run it.
  `test/editor/run.mjs` says what it needs.
