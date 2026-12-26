# AGENTS.md

Neovim plugin (Lua): visualizes pressed keys in a one-line floating overlay (Neovim 0.12+).

## Layout

- `lua/key-visualizer/` — all logic. Module name contains a hyphen, so always `require('key-visualizer...')` with quotes; it is not a valid Lua identifier.
- `plugin/key-visualizer.lua` — startup script, sourced on every Neovim start. Keep it guarded by `vim.g.loaded_key_visualizer` and do not `require()` heavy modules from it.
- `doc/key-visualizer.txt` — help doc; `doc/tags` is gitignored. After editing the doc, regenerate with `:helptags doc`.

## Commands

- `make fmt` — stylua; `make lint` — selene. Run both before finishing. stylua/selene are external binaries (not vendored); see README tooling table for install.
- No test suite exists. Verify changes in the sandbox: `nvim -u dev/init.lua`, then `:KeyVisualizer`, `:checkhealth key-visualizer`, `:h key-visualizer`.
- `dev/init.lua` auto-prepends the repo to `runtimepath` and calls `setup()` with defaults.
- No CI. Lint + sandbox checks are the only gates.

## Toolchain constraints

- Target LuaJIT / Lua 5.1 (`base = "lua51"` in `vim.toml`, `.luarc.json` version). No Lua 5.2+ syntax (e.g. integer division `//`, bitwise operators).
- Requires Neovim >= 0.12; `health.lua` only warns on older versions, it does not hard-fail.
- Style is enforced by `.stylua.toml` (100 cols, 2-space indent, single quotes); run `make fmt` instead of hand-formatting.
- LSP type completion for `vim.*` needs `VIMRUNTIME` exported (see README); absence does not break lint.

## Conventions

- Config flow: user opts merge into `config.defaults` via `vim.tbl_deep_extend('force', ...)` in `config.setup()`; read active settings from `config.options`, never from `defaults`. Exception: `exclude` is a list, so a user table replaces the default list wholesale (deep-merging would extend it and `{}` could not clear it).
- deepcopy discipline: `tbl_deep_extend` can leave nested tables (`offset`, `item_separator`) aliasing `M.defaults` or the caller's opts, and direct writes into `config.options` would then pollute the defaults. Every merge/fallback path that yields a table goes through `vim.deepcopy` — keep it that way for any new table-valued option.
- Adding a config option requires all of: entry in `config.defaults`, a `validators` entry (`validate()` strips any option lacking a validator and warns "unknown option"), both `KeyVisualizerConfig`/`KeyVisualizerOptions` classes, README, and `doc/key-visualizer.txt`.
- Option readers must tolerate invalid values, because direct writes into `config.options` bypass `validate()`; guard types the way `place`, `arm_hide_timer`, and `sanitize_text` do.
- `setup()` is the single entry point from `init.lua`; keep new modules behind it. Re-setup nuance: the _first_ `setup({ enabled = false })` must not stop a running capture; only a later `setup()` does (see `was_configured` in `M.setup`).
- Module wiring: `keys.lua` stays UI-free and must not require `window.lua`; it reports history changes through the `keys.on_update` listener, which `setup()` wires to `window.render`. Listener contract: called with the live history list (oldest first, read-only; renders coalesce to one per input cycle) and with `nil` when capture stops. The reverse channel `window.on_idle_hide` (also wired in `setup()`) fires after the idle-hide timer closes the overlay, and only when `clear_on_hide` allows it: `keys.clear_history` drops the history without notifying `on_update`, since that path hides the overlay itself.
- `window.lua` keeps one reused scratch buffer and one float window. `render`/`hide` bump a `generation` counter so a hide queued by an expired timer is discarded after a newer render — never bypass that check.
- Execution context: never call `vim.api` directly from a `vim.on_key()` or luv timer callback (E5560); dispatch UI work via `vim.schedule`/`vim.schedule_wrap`, as `keys.record` and `window.arm_hide_timer` do. Deregistering the key handler from inside its own callback re-enters dispatch — schedule the stop instead (see `keys.on_key`).
- `:KeyVisualizer` routes to `M.command(action)` in `init.lua`; the command auto-runs `setup()` with defaults when the user never configured the plugin.
