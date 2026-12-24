# file-tree-aerial.nvim

A lightweight Neovim side panel for browsing functions, methods, classes,
interfaces, structs, and enums in the current file, with direct navigation and
Git change markers.

## Installation

With lazy.nvim:

```lua
{
  "luisfer-cli/file-tree-aerial.nvim",
  config = function()
    require("file-tree-aerial").setup({ auto_open = false })
  end,
}
```

The plugin has no external dependencies. It uses Treesitter when a parser is
available and falls back to a simple detector for `class`, `function`, and
`def` declarations.

## Usage

- `:FileTreeAerial` — toggle the panel.
- `:FileTreeAerialRefresh` — re-analyze the current file.
- `<CR>` on a symbol — jump to its declaration.
- `q` — close the panel.

Symbols containing lines changed in the current commit are marked with `●` and
the `DiagnosticWarn` highlight. The comparison is `HEAD^..HEAD`; no markers
appear for the first commit or outside a Git repository.

The panel refreshes automatically when editing, saving, entering a buffer,
returning to Neovim, or detecting an external file change.

## Configuration

```lua
require("file-tree-aerial").setup({
  auto_open = false,
  width = 36,
  position = "left", -- "left" or "right"
  show_git = true,
  symbol_icons = {
    Class = "C",
    Function = "ƒ",
    Method = "m",
  },
})
```
