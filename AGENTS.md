# AGENTS.md

Neovim plugin (Lua): visualizes pressed keys in a one-line floating overlay (Neovim 0.13+).

## Layout

- `lua/key-visualizer/` — all logic (`init`/`config`/`keys`/`window`/`health`). Module name contains a hyphen, so always `require('key-visualizer...')` with quotes; it is not a valid Lua identifier.
- `plugin/key-visualizer.lua` — startup script, sourced on every Neovim start. Keep it guarded by `vim.g.loaded_key_visualizer` and free of file-scope `require()`s; the command callback requires `key-visualizer` lazily.
- `doc/key-visualizer.txt` — Vim help doc: follow help-file conventions (78-col body hard-indented with tabs per the `noet` modeline, tab-aligned `*tag*` anchors, `|reference|` links, `>lua` code blocks), not Markdown. `doc/tags` is gitignored; after editing, regenerate with `:helptags doc`.

## Commands

- `make fmt` — stylua (rewrites sources); `make lint` — selene. Run both before finishing. stylua/selene are external binaries, not vendored; see the README tooling table.
- No test suite and no CI — lint plus the sandbox is the only gate. Verify changes in the sandbox: `nvim -u dev/init.lua`, then `:KeyVisualizer`, `:checkhealth key-visualizer`, `:h key-visualizer`.
- `dev/init.lua` auto-prepends the repo to `runtimepath` and calls `setup()` with defaults.

## Toolchain constraints

- Target LuaJIT / Lua 5.1 (`base = "lua51"` in `vim.toml`, `.luarc.json` version). No Lua 5.2+ syntax (e.g. integer division `//`, bitwise operators).
- Neovim >= 0.13 is a code-level requirement (`window.lua` renders via the 0.13 `nvim_buf_set_lines()` String overload); `health.lua` only warns on older versions, it does not hard-fail.
- Style is enforced by `.stylua.toml` (100 cols, 2-space indent, single quotes); run `make fmt` instead of hand-formatting.
- LSP type completion for `vim.*` needs `VIMRUNTIME` exported (see README); absence does not break lint.

## Config conventions

- Config flow: user opts merge into `config.defaults` via `vim.tbl_deep_extend('force', ...)` in `config.setup()`; read active settings from `config.options`, never from `defaults`. Exception: `exclude_keys` and `exclude_mode` are lists, so a user table replaces the default list wholesale (deep-merging would extend it and `{}` could not clear it).
- `exclude_keys` patterns match the whole display text (prettified `keytrans()` form), not raw bytes; excluded input is dropped before history — no repaint, no hide-timer re-arm, no `max_keys` slot.
- deepcopy discipline: `tbl_deep_extend` can leave nested tables (`offset`, `item_separator`) aliasing `M.defaults` or the caller's opts, and direct writes into `config.options` would then pollute the defaults. Every merge/fallback path that yields a table goes through `vim.deepcopy` — keep it that way for any new table-valued option.
- Option readers must tolerate invalid values, because direct writes into `config.options` bypass `validate()`; guard types the way `place`, `arm_hide_timer`, and `sanitize_text` do.
- Adding a config option requires all of: entry in `config.defaults`, a `validators` entry (`validate()` strips any option lacking a validator and warns "unknown option"), both `KeyVisualizerConfig`/`KeyVisualizerOptions` classes, README, and `doc/key-visualizer.txt`.
- Mode gating is split across two files: `MODES` in `config.lua` whitelists the chars the `exclude_mode` validator accepts; `MODE_FAMILIES` in `keys.lua` normalizes the first char of `mode()` (`V`/`S`/Ctrl-V/Ctrl-S to `v`/`s`). Keep the two in sync when touching modes. Prompt/shell modes (`r...`, hit-enter, `!`) are outside the set and invisible to `vim.on_key()`. `c` covers only the command line: in 0.13 the cmdwin and Ex mode are ordinary buffers, so their input is judged by the mode typed there (`n`, `i`, ...), never `c`.

## Wiring (`setup()` in `init.lua`)

- `setup()` is the single entry point; keep new modules behind it. Re-setup nuance: the _first_ `setup({ enabled = false })` must not stop a running capture; only a later `setup()` does (see `was_configured` in `M.setup`).
- `:KeyVisualizer` routes to `M.command(action)`; the command auto-runs `setup()` with defaults when the user never configured the plugin. The valid actions (`start|stop|toggle`) are hardcoded twice — the completion list in `plugin/key-visualizer.lua` and the validation in `M.command` — change both together.
- `keys.lua` stays UI-free and must not require `window.lua`. `setup()` wires two channels:
  - `keys.on_update` → a guarded `window.render`, called with the live history list (oldest first, read-only; renders coalesce to one per input cycle) and with `nil` when capture stops. Deferred renders re-check `exclude_mode` at run time and call `window.hide_and_clear()` instead when it is set; the `nil` stop signal always passes through. The guard deliberately omits an `is_visible()` check (unlike the `ModeChanged` autocmd): pending entries must clear even while the overlay is hidden.
  - `window.on_hide` → `keys.clear_history`, fired by `window.hide_and_clear()` (idle-timer expiry, or setup()'s `ModeChanged` autocmd / the deferred render on entering an `exclude_mode` mode; only the autocmd guards with `is_visible()`, so the render path fires the clear even while the overlay is hidden) and only when `clear_on_hide` allows it. `keys.clear_history` drops the history without notifying `on_update`, since every `hide_and_clear()` path has already hidden the overlay.
- `setup()` also owns the group's two autocmds: `VimResized` re-renders a visible overlay only when the current mode is not excluded (that repaint intentionally re-arms the hide timer) and `ModeChanged` hides a visible overlay on entering an `exclude_mode` mode.

## Execution context

- Never call deferred `vim.api` functions from a `vim.on_key()` or luv timer callback (E5560); only `api-fast` ones may be called directly — `keys.mode_excluded()` (called from `keys.on_key`) relies on this for its `nvim_get_mode()` query, skipping it entirely when `exclude_mode` is empty. Dispatch UI work via `vim.schedule`/`vim.schedule_wrap`, as `keys.record` and `window.arm_hide_timer` do.
- Deregistering the key handler from inside its own callback re-enters dispatch — schedule the stop instead (see `keys.on_key`). Any error raised there takes capture down with it (scheduled stop + ERROR notify), so a "capture mysteriously stopped" report points at the handler.
- The `on_key` callback must return nil; returning a string would replace (and `""` discard) the user's input.
- The `vim.on_key` callback runs _before_ the key dispatches, so `keys.on_key`'s mode gate judges a mode-changing key (`<Esc>`, `i`, ...) by the mode it was typed in; `ModeChanged` fires _after_ the new mode is active, so `nvim_get_mode()` there returns the mode just entered. Do not swap those two semantics.

## Overlay (`window.lua`)

- Keeps one reused scratch buffer and one float window. `render`/`hide` bump a `generation` counter so a hide queued by an expired timer is discarded after a newer render — never bypass that check.
- Floats are tabpage-scoped: `ensure_window()` closes and reopens the overlay after a tab switch. A float config the API rejects (`border`, `zindex`) is retried once with `border = 'rounded'`; the `notify_once` messages must stay stable across renders or they stop deduplicating. `winhighlight` is a window-local option, not a float config key (E5113 otherwise — and the retry would mask the real error).
- The `avoid_cursor` collision check ("opposite"/"hide" only; any other value skips it) runs after the float is open and compares the cursor's screen row to the actual window position (`nvim_open_win()` may clamp the requested row), widened by `avoid_cursor_margin` rows above/below; on a collision "opposite" retries exactly once with the inverted vertical anchor (that placement is not re-checked) and "hide" hides the overlay, re-arms the hide timer and returns before painting, keeping the history.
- Highlight math: `text_ranges()` returns byte ranges for the _untruncated_ joined line; the `paint*` helpers shift them by the bytes `fit_left()` dropped. Keep the entry/separator/decoration range sets disjoint and covering every byte — paint assumes exactly one extmark per byte, no priority rules.
- Adding a highlight group requires all of: `define_highlights()` in `window.lua` (re-run on every render with `default = true` so colorscheme changes don't wipe it), the README Highlights list, and `doc/key-visualizer.txt`.

## Git conventions

- Feature commits carry their own README, `doc/key-visualizer.txt`, and AGENTS.md updates (seen throughout the history); breaking config changes use a `feat!:` subject.

## Design-accepted limitations — do not "fix"

- Keys consumed by `getchar()`/`getcharstr()` never reach `vim.on_key()`.
- Batched input (paste, mapping expansion) is one history entry, never split per key.
