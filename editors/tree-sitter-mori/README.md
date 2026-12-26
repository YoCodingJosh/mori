# Mori for tree-sitter

The grammar that gives Neovim, Helix and other editors Mori's colors and folds. `mori lsp` does the
rest: errors, completion, types and formatting.

## Neovim

Neovim 0.11 or later needs a C compiler and no plugin. In a copy of this repository:

```sh
cd editors/tree-sitter-mori
site=~/.local/share/nvim/site
mkdir -p $site/parser $site/queries/mori
cc -O2 -shared -fPIC -I src -o $site/parser/mori.so src/parser.c src/scanner.c
cp queries/*.scm $site/queries/mori/
```

Then put this in `init.lua`, beside [the language server's setup](../vscode/README.md#neovim):

```lua
vim.filetype.add({ extension = { mori = "mori" } })
vim.api.nvim_create_autocmd("FileType", {
  pattern = "mori",
  callback = function()
    vim.treesitter.start()
    -- For folds as well:
    -- vim.wo[0][0].foldmethod = "expr"
    -- vim.wo[0][0].foldexpr = "v:lua.vim.treesitter.foldexpr()"
  end,
})
```

Run the shell commands again after an update that changes the grammar.

## Working on the grammar

`docs/grammar.md` is the source of truth, and `grammar.js` follows it. `src/scanner.c` decides where
a newline ends a statement. `src/parser.c` and the JSON files are made from `grammar.js`, and are
here so that an editor needs no more than a C compiler.

- `npm ci` installs the version of tree-sitter that makes them, and `npm run generate` runs it.
- `npm test` needs Mori built, with `dune build`. It compares the tree of every Mori program in the
  repository with `mori parse`'s, and checks the colors in `test/highlight/`.
