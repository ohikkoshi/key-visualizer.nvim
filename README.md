# key-visualizer.nvim

Key visualizer plugin for [Neovim](https://neovim.io): shows the keys you
press in a one-line floating overlay (bottom-center by default), which
hides itself shortly after you stop typing.

## Requirements

- Neovim >= 0.13

## Installation

### [lazy.nvim](https://github.com/folke/lazy.nvim)

```lua
{
  "ohikkoshi/key-visualizer.nvim",
  config = function()
    require("key-visualizer").setup({})
  end,
}
```

### [packer.nvim](https://github.com/wbthomason/packer.nvim)

```lua
use({
  "ohikkoshi/key-visualizer.nvim",
  config = function()
    require("key-visualizer").setup({})
  end,
})
```

### Manual

```sh
git clone https://github.com/ohikkoshi/key-visualizer.nvim \
  ~/.local/share/nvim/site/pack/plugins/start/key-visualizer.nvim
```

## Usage

```vim
:KeyVisualizer           " toggle the overlay
:KeyVisualizer start     " explicit on
:KeyVisualizer stop      " explicit off
```

The overlay lists recent keys on one line, newest on the right, and hides
after a moment of inactivity. If you never call `setup()`, the first
`:KeyVisualizer` uses the defaults.

Run `:h key-visualizer` after installing for the in-editor help.

### Configuration

```lua
require("key-visualizer").setup({
  show = "typed",        -- "typed" = raw input, "key" = after mappings
  max_keys = 10,         -- entries kept in the history
  hide_after = 1500,     -- ms without input before hiding; <= 0 keeps it visible
  clear_on_hide = true,  -- every automatic hide (idle timer expiry or
                         -- entering an exclude_mode mode) also clears
                         -- the history, so the next show starts empty;
                         -- false keeps the old entries until the
                         -- capture stops
  position = "bottom-center", -- one of: bottom-*/top-* (right|left|center)
  offset = { row = 0, col = 0 }, -- shift from the anchor: +row down, +col right
  avoid_cursor = "none", -- while the cursor is on or near the overlay's
                         -- rows: "none" keeps the position, "opposite"
                         -- moves to the opposite vertical edge, "hide"
                         -- hides the overlay until the next input after
                         -- the cursor leaves
  avoid_cursor_margin = 3, -- with avoid_cursor "opposite"/"hide": the band
                         -- also counts this many rows above/below the
                         -- drawn rows (border included) as a collision;
                         -- 0 counts only overlapping rows
  border = "rounded",    -- |nvim_open_win()| border style, or "none"
  zindex = 200,
  separator = " ",
  item_separator = { left = "", right = "" },
                         -- per-entry decoration: "left" is prepended and
                         -- "right" appended to every entry, before they
                         -- are joined with "separator"
  exclude_keys = { "Mouse", "Drag", "Release", "ScrollWheel" },
                         -- Lua patterns; entries whose display text matches
                         -- one are not recorded. The default hides mouse
                         -- input (clicks, drags, wheel). {} replaces the
                         -- list entirely (a deep merge would not).
  exclude_mode = {},     -- mode chars whose input stays hidden: "n" normal
                         -- (operator-pending and i_CTRL-O included), "v"
                         -- visual, "s" select, "i" insert, "R" replace,
                         -- "c" cmdline (cmdwin/Ex input counts as "n"/"i"
                         -- on Nvim 0.13+), "t" terminal. Entering a listed
                         -- mode also hides a visible overlay right away;
                         -- {} shows every mode
  enabled = false,       -- true: start capturing from setup(); a later
                         -- setup() reapplies the flag: false stops a
                         -- running capture, true restarts one that the
                         -- command stopped
})
```

### Highlights

- `KeyVisualizerNormal` — overlay window text (links to `NormalFloat`)
- `KeyVisualizerBorder` — overlay border (links to `FloatBorder`)
- `KeyVisualizerSpecial` — an entry containing a `<...>` key group, painted as a whole (`<C-a>`; a batch mixing text and keys, e.g. a pasted `<Leader>e`, counts too — plain-text entries keep `KeyVisualizerNormal`) (links to `Special`)
- `KeyVisualizerSeparator` — separator between entries (links to `NormalFloat`); separator bytes keep this group even when the separator displays as a key group (`<Tab>`, a literal `<b>`)
- `KeyVisualizerNormalSeparator` — `item_separator` decoration around entries shown as plain text, e.g. typed characters (links to `NormalFloat`)
- `KeyVisualizerSpecialSeparator` — `item_separator` decoration around entries containing `<...>` key groups (`<C-a>`, `<Esc>`; a mixed batch counts as special) (links to `Special`)

### Limitations

- Keys consumed by `getchar()`/`getcharstr()` never reach `vim.on_key()`
  and are not displayed.
- Input arriving in one batch (paste, mapping expansion) is shown as a
  single entry; it is not split per key. An `exclude_keys` pattern matching any
  part of the batch hides the whole entry.
- Mouse input (clicks, drags, wheel) is captured like keys, but hidden by
  the default `exclude_keys` patterns. Patterns apply to the whole rendered
  entry, so a batch mixing an excluded key with other text disappears as
  a whole; use keycode-form patterns like `"<Release>"` to stay precise.
- With `avoid_cursor = "opposite"` or `"hide"`, a cursor move itself does
  not repaint the overlay, and input excluded by an `exclude_keys` pattern
  never repaints it either, so a cursor move right after such input (e.g.
  a mouse click) is reflected only when the next recorded input repaints.

## Development

### Sandbox

Launch a Neovim instance with only this plugin loaded:

```sh
nvim -u dev/init.lua
```

Useful checks inside the sandbox:

- `:KeyVisualizer`, then type around — the overlay should track your keys
  and fade out when you stop
- `:checkhealth key-visualizer` — Neovim version check
- `:helptags doc` then `:h key-visualizer` — help document

### Tooling

| Tool | Purpose | Command |
|---|---|---|
| [stylua](https://github.com/JohnnyMorganz/StyLua) | formatter | `make fmt` |
| [selene](https://github.com/Kampfkarren/selene) | linter | `make lint` |
| [lua-language-server](https://luals.github.io/) | LSP (optional) | — |

`.luarc.json` resolves the Neovim API annotations from `${env:VIMRUNTIME}`.
Export the variable in your shell so completion for `vim.*` works:

```sh
export VIMRUNTIME=$(nvim --headless -c 'echo $VIMRUNTIME' -c 'qa!' 2>/dev/null | tail -n1)
```

If it is not set, `vim` is still recognized as a global (no false
diagnostics), only the `vim.*` type completion is unavailable.

## License

[MIT](LICENSE)
