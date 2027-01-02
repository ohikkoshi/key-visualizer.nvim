-- Overlay rendering.
--
-- One floating window, one line: history entries wrapped in the configured
-- item_separator sides, joined by the configured separator, newest on the
-- right. The window is created lazily on the first render and hidden again
-- after `hide_after` ms without input; that idle hide also clears the key
-- history when `clear_on_hide` is enabled.

local config = require('key-visualizer.config')

local M = {}

local ns = vim.api.nvim_create_namespace('key-visualizer.window')
-- A failed timer creation is unrecoverable; assert once instead of
-- nil-checking every timer call.
local timer = assert(vim.uv.new_timer(), 'key-visualizer: uv.new_timer() failed')

---@type integer? Scratch buffer, reused across show/hide.
local bufnr
---@type integer? Floating window id, nil while hidden.
local winid

---Bumped on every render and hide so a hide queued by an expired timer can
---detect a newer render and skip itself instead of closing the new overlay.
local generation = 0

---Called with no arguments after hide_and_clear() has closed the overlay,
---and only when options.clear_on_hide allows clearing: on idle-timer
---expiry or when a display-disabled mode is entered. Assigned by setup()
---(to keys.clear_history); nil until then.
---@type (fun(): any)?
M.on_hide = nil

---Default highlight groups. Reapplied on every render so the overlay stays
---styled after colorscheme changes; `default = true` keeps user definitions.
local function define_highlights()
  vim.api.nvim_set_hl(0, 'KeyVisualizerNormal', { link = 'NormalFloat', default = true })
  vim.api.nvim_set_hl(0, 'KeyVisualizerBorder', { link = 'FloatBorder', default = true })
  vim.api.nvim_set_hl(0, 'KeyVisualizerSpecial', { link = 'Special', default = true })
  vim.api.nvim_set_hl(0, 'KeyVisualizerSeparator', { link = 'NormalFloat', default = true })
  vim.api.nvim_set_hl(0, 'KeyVisualizerNormalSeparator', { link = 'NormalFloat', default = true })
  vim.api.nvim_set_hl(0, 'KeyVisualizerSpecialSeparator', { link = 'Special', default = true })
end

---Editor grid size. Falls back to 80x24 when no UI is attached (headless).
---@return integer cols
---@return integer rows
local function grid_size()
  local ui = vim.api.nvim_list_uis()[1]
  if not ui then
    return 80, 24
  end
  return ui.width, ui.height
end

---Truncate text from the left to max_cells display cells, keeping the newest
---entries. The line holds no control bytes and every UTF-8 character's width
---is <= its byte count, so the last max_cells bytes fit; only the continuation
---bytes of a character cut at the left edge need dropping.
---@param text string
---@param max_cells integer
---@return string
local function fit_left(text, max_cells)
  if vim.fn.strwidth(text) <= max_cells then
    return text
  end
  local s = text:sub(-max_cells)
  return (s:gsub('^[\128-\191]+', ''))
end

---Placement (row/col/width/height, 0-based editor cells) anchored per
---options.position plus options.offset, clamped to the anchor range.
---@param width integer Window width in cells.
---@param invert? boolean Swap the vertical anchor (top <-> bottom) for cursor
---avoidance; the horizontal anchor, width and offset handling are unchanged.
---@return { row: integer, col: integer, width: integer, height: integer }
local function place(width, invert)
  local cols, rows = grid_size()
  local opts = config.options
  -- Lower bound: on degenerate grids cols - 2 <= 0 would make
  -- nvim_open_win() error every render.
  width = math.max(1, math.min(width, cols - 2))
  local frame = opts.border ~= 'none' and 2 or 0
  local height = 1 + frame
  -- Outer width including the border, so horizontal anchoring matches the
  -- vertical one (which already accounts for the border rows).
  local outer = width + frame
  -- type() guard: direct writes into config.options bypass validation.
  local position = type(opts.position) == 'string' and opts.position or config.defaults.position
  local top = position:match('^top') ~= nil
  if invert then
    top = not top
  end
  local row = top and 0 or (rows - height - 1)
  local col
  if position:match('right$') then
    col = cols - outer
  elseif position:match('left$') then
    col = 0
  else
    col = math.floor((cols - outer) / 2)
  end
  -- Missing fields are tolerated: direct writes bypass the setup() merge.
  local offset = opts.offset or {}
  row = row + (offset.row or 0)
  col = col + (offset.col or 0)
  row = math.max(0, math.min(row, rows - height - 1))
  col = math.max(0, math.min(col, cols - outer))
  return { row = row, col = col, width = width, height = height }
end

---Make sure the scratch buffer exists.
---@return integer
local function ensure_buf()
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    bufnr = vim.api.nvim_create_buf(false, true)
    local bo = vim.bo[bufnr]
    bo.bufhidden = 'hide'
    bo.buftype = 'nofile'
    bo.swapfile = false
  end
  return bufnr
end

---Warn once per distinct error when the API rejects the float config (e.g.
---a border style unknown to this Neovim version). The message must stay
---stable across renders for notify_once to deduplicate it.
---@param err any pcall error message.
local function notify_config_error(err)
  vim.notify_once(
    ('key-visualizer: invalid float config (%s); falling back to border "rounded"'):format(
      tostring(err)
    ),
    vim.log.levels.WARN
  )
end

---Warn once when even the 'rounded' fallback is rejected (e.g. an invalid
---zindex written directly into config.options); rendering is then skipped.
---@param err any pcall error message.
local function notify_fallback_error(err)
  vim.notify_once(
    ('key-visualizer: cannot open overlay (%s)'):format(tostring(err)),
    vim.log.levels.ERROR
  )
end

---Create or reposition the floating window. Render runs in a vim.schedule
---callback, where an escaping error would print a traceback on every input
---cycle, so a rejected config is retried once with a 'rounded' border.
---@param placement { row: integer, col: integer, width: integer, height: integer }
---@return boolean ok false when the window could not be opened or updated
local function ensure_window(placement)
  local opts = config.options
  local float_config = {
    relative = 'editor',
    row = placement.row,
    col = placement.col,
    width = placement.width,
    border = opts.border,
    zindex = opts.zindex,
  }
  -- A float belongs to the tab page it was opened in; after a tab switch,
  -- reopen it in the current one so the overlay stays visible.
  if
    winid
    and vim.api.nvim_win_is_valid(winid)
    and vim.api.nvim_win_get_tabpage(winid) ~= vim.api.nvim_get_current_tabpage()
  then
    vim.api.nvim_win_close(winid, true)
    winid = nil
  end
  if winid and vim.api.nvim_win_is_valid(winid) then
    local ok, err = pcall(vim.api.nvim_win_set_config, winid, float_config)
    if not ok then
      notify_config_error(err)
      float_config.border = 'rounded'
      ok, err = pcall(vim.api.nvim_win_set_config, winid, float_config)
      if not ok then
        notify_fallback_error(err)
        return false
      end
    end
    return true
  end
  float_config.height = 1
  float_config.style = 'minimal'
  float_config.focusable = false
  float_config.noautocmd = true
  local ok, win = pcall(vim.api.nvim_open_win, ensure_buf(), false, float_config)
  if not ok then
    notify_config_error(win)
    float_config.border = 'rounded'
    ok, win = pcall(vim.api.nvim_open_win, ensure_buf(), false, float_config)
    if not ok then
      notify_fallback_error(win)
      return false
    end
  end
  winid = win
  -- winhighlight is a window option, not a float config key (E5113 otherwise).
  vim.wo[winid].winhighlight = 'Normal:KeyVisualizerNormal,FloatBorder:KeyVisualizerBorder'
  return true
end

---Hide the overlay, keeping the buffer for reuse. Safe to call anytime.
function M.hide()
  generation = generation + 1
  timer:stop()
  if winid and vim.api.nvim_win_is_valid(winid) then
    vim.api.nvim_win_close(winid, true)
  end
  winid = nil
end

---Whether the overlay window is currently open.
---@return boolean
function M.is_visible()
  return winid ~= nil and vim.api.nvim_win_is_valid(winid)
end

---Hide the overlay and, when options.clear_on_hide allows it, clear the key
---history through the on_hide listener. Used by the expired idle timer
---and by setup()'s hide paths (the ModeChanged autocmd and the guarded
---on_update render) hiding the overlay on a mode listed in
---options.exclude_mode. Safe while the overlay is hidden: hide() is a
---no-op then and only the clear path runs, so a repeat call after
---another hide path already hid the overlay is harmless.
function M.hide_and_clear()
  M.hide()
  -- type() guard: direct writes bypass validation; an invalid value
  -- behaves like the default (clear).
  local clear = config.options.clear_on_hide
  if type(clear) ~= 'boolean' then
    clear = config.defaults.clear_on_hide
  end
  -- Read the live listener so one wired (or cleared) after the timer was
  -- armed is honored.
  local listener = M.on_hide
  if clear and listener then
    listener()
  end
end

---(Re)arm the idle-hide timer. vim.api cannot be called from a luv callback
---(E5560), hence schedule_wrap; the generation check discards a hide queued
---before a newer render.
local function arm_hide_timer()
  timer:stop()
  -- type() guard: direct writes bypass validation; an invalid value keeps
  -- the overlay visible, like <= 0.
  local delay = config.options.hide_after
  if type(delay) == 'number' and delay > 0 then
    local gen = generation
    timer:start(
      delay,
      0,
      vim.schedule_wrap(function()
        if gen == generation then
          M.hide_and_clear()
        end
      end)
    )
  end
end

---A byte range (1-based, inclusive at both ends) inside the joined text.
---`special`: the entry displays as <...> key groups (selects highlights).
---@class KeyVisualizerRange
---@field first integer
---@field last integer
---@field special? boolean

---Byte ranges of the entries, separators and decorations in the joined text
---(<deco_left><entry><deco_right> joined by sep). Lengths come from the same
---sanitized strings render() concatenates, so ranges always match the text.
---The three sets are disjoint and cover every byte.
---@param entries string[] Raw (undecorated) entries, oldest first
---@param sep string Sanitized separator
---@param deco_left string Sanitized left decoration
---@param deco_right string Sanitized right decoration
---@return KeyVisualizerRange[] entry_ranges
---@return KeyVisualizerRange[] sep_ranges
---@return KeyVisualizerRange[] deco_ranges
local function text_ranges(entries, sep, deco_left, deco_right)
  local dl, dr = #deco_left, #deco_right
  local entry_ranges, sep_ranges, deco_ranges = {}, {}, {}
  local pos = 1
  for i = 1, #entries do
    local special = entries[i]:find('<[^<>]->') ~= nil
    if dl > 0 then
      table.insert(deco_ranges, { first = pos, last = pos + dl - 1, special = special })
      pos = pos + dl
    end
    table.insert(entry_ranges, { first = pos, last = pos + #entries[i] - 1, special = special })
    pos = pos + #entries[i]
    if dr > 0 then
      table.insert(deco_ranges, { first = pos, last = pos + dr - 1, special = special })
      pos = pos + dr
    end
    if i < #entries then
      if #sep > 0 then
        table.insert(sep_ranges, { first = pos, last = pos + #sep - 1 })
      end
      pos = pos + #sep
    end
  end
  return entry_ranges, sep_ranges, deco_ranges
end

---Highlight every range with one group. Ranges are in untruncated
---coordinates: they are shifted by the bytes fit_left() dropped, fully
---dropped ranges are skipped and partially visible ones clamped.
---@param buf integer Scratch buffer holding the rendered line.
---@param dropped integer Bytes fit_left() removed from the left of the text.
---@param ranges KeyVisualizerRange[]
---@param hl_group string
local function paint_ranges(buf, dropped, ranges, hl_group)
  for _, range in ipairs(ranges) do
    local first = math.max(range.first - dropped, 1)
    local last = range.last - dropped
    if last >= first then
      vim.api.nvim_buf_set_extmark(buf, ns, 0, first - 1, {
        end_col = last,
        hl_group = hl_group,
      })
    end
  end
end

---Highlight only the `special` entries, each as a whole (so <Leader>e never
---splits between groups); shifting as in paint_ranges().
---@param buf integer Scratch buffer holding the rendered line.
---@param dropped integer Bytes fit_left() removed from the left of the text.
---@param ranges KeyVisualizerRange[] Entry ranges, flagged by text_ranges()
---@param hl_group string
local function paint_special_entries(buf, dropped, ranges, hl_group)
  for _, range in ipairs(ranges) do
    if range.special then
      local first = math.max(range.first - dropped, 1)
      local last = range.last - dropped
      if last >= first then
        vim.api.nvim_buf_set_extmark(buf, ns, 0, first - 1, {
          end_col = last,
          hl_group = hl_group,
        })
      end
    end
  end
end

---Highlight decorations, picking the group by the range's `special` flag;
---shifting as in paint_ranges().
---@param buf integer Scratch buffer holding the rendered line.
---@param dropped integer Bytes fit_left() removed from the left of the text.
---@param ranges KeyVisualizerRange[] Decoration ranges, flagged by text_ranges()
---@param normal_hl string Group for decoration of plain-text entries
---@param special_hl string Group for decoration of <...>-display entries
local function paint_decorations(buf, dropped, ranges, normal_hl, special_hl)
  for _, range in ipairs(ranges) do
    local first = math.max(range.first - dropped, 1)
    local last = range.last - dropped
    if last >= first then
      vim.api.nvim_buf_set_extmark(buf, ns, 0, first - 1, {
        end_col = last,
        hl_group = range.special and special_hl or normal_hl,
      })
    end
  end
end

---Repaint the line's highlights. The range sets are disjoint, so each byte
---gets at most one extmark and no priority rules apply.
---@param buf integer Scratch buffer holding the rendered line.
---@param dropped integer Bytes fit_left() removed from the left of the text.
---@param entry_ranges KeyVisualizerRange[]
---@param sep_ranges KeyVisualizerRange[]
---@param deco_ranges KeyVisualizerRange[]
local function paint(buf, dropped, entry_ranges, sep_ranges, deco_ranges)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  paint_ranges(buf, dropped, sep_ranges, 'KeyVisualizerSeparator')
  paint_special_entries(buf, dropped, entry_ranges, 'KeyVisualizerSpecial')
  paint_decorations(
    buf,
    dropped,
    deco_ranges,
    'KeyVisualizerNormalSeparator',
    'KeyVisualizerSpecialSeparator'
  )
end

---Convert control characters to keytrans form (<Tab> etc.) so fit_left()'s
---cell math stays valid. Done at render time to cover direct writes into
---config.options; a non-string value falls back silently.
---@param value unknown
---@param fallback string
---@return string
local function sanitize_text(value, fallback)
  if type(value) ~= 'string' then
    return fallback
  end
  return (value:gsub('%c', vim.fn.keytrans))
end

---The cursor's row on the screen grid (0-based), or nil when it cannot be
---determined. win_screenpos() is 1-based and includes the tabline; winline()
---is the cursor's 1-based row from its window's first text row (a stray < 1
---makes the row unusable). Render runs in a vim.schedule callback, so these
---calls are outside the vim.api restriction of |vim.on_key()| and luv
---callbacks.
---@return integer?
local function cursor_screen_row()
  local winpos = vim.fn.win_screenpos(vim.fn.winnr())
  -- {0, 0} means the window was not found.
  if winpos[1] == 0 then
    return nil
  end
  local line = vim.fn.winline()
  if type(line) ~= 'number' or line < 1 then
    return nil
  end
  -- winline() counts from the window's first text row while win_screenpos()
  -- returns its top row, so add back a displayed 'winbar' (getwininfo()'s
  -- "winbar"). The current window always has a getwininfo() entry; the
  -- guards match this module's style of tolerating malformed values.
  local info = vim.fn.getwininfo(vim.fn.win_getid())[1]
  local winbar = type(info) == 'table' and tonumber(info.winbar) or 0
  return winpos[1] + line - 2 + winbar
end

---Redraw the overlay with the given history and rearm the idle-hide timer.
---@param entries string[]? Entries (oldest first); nil or empty hides the overlay.
function M.render(entries)
  define_highlights()
  if not entries or #entries == 0 then
    M.hide()
    return
  end
  -- Invalidate a hide queued by an already-expired idle timer.
  generation = generation + 1
  local cols = grid_size()
  local sep = sanitize_text(config.options.separator, config.defaults.separator)
  -- type() guard: direct writes bypass validation.
  local deco = config.options.item_separator
  if type(deco) ~= 'table' then
    deco = config.defaults.item_separator
  end
  local deco_left = sanitize_text(deco.left, config.defaults.item_separator.left)
  local deco_right = sanitize_text(deco.right, config.defaults.item_separator.right)
  local decorated = {}
  for i, entry in ipairs(entries) do
    decorated[i] = deco_left .. entry .. deco_right
  end
  local text = table.concat(decorated, sep)
  local entry_ranges, sep_ranges, deco_ranges = text_ranges(entries, sep, deco_left, deco_right)
  local line = fit_left(text, math.max(1, cols - 2))
  -- Use the return value: the module-level bufnr is typed optional.
  local buf = ensure_buf()
  local width = vim.fn.strwidth(line)
  local placement = place(width)
  if not ensure_window(placement) then
    M.hide()
    return
  end
  -- avoid_cursor: compare the placed float's occupied rows (border
  -- included; nvim_open_win() may have clamped the requested row, hence
  -- the real position), widened by options.avoid_cursor_margin rows above
  -- and below, with the cursor's screen row. On a collision "opposite"
  -- reopens at the inverted vertical anchor and "hide" closes the
  -- overlay; any other value skips the check (direct writes into
  -- config.options bypass validate()). The opposite retry happens
  -- exactly once: the inverted placement is not re-checked, so a cursor
  -- inside its widened band (tiny grids or a large margin) keeps it
  -- shown overlapping. The reopen reuses the just-accepted config, so
  -- its failure is not handled: the overlay would stay at the colliding
  -- placement.
  local win = winid
  local avoid = config.options.avoid_cursor
  if (avoid == 'opposite' or avoid == 'hide') and win then
    -- type() guard: direct writes bypass validation; the condition
    -- mirrors the validator, so invalid values (negative, fractional or
    -- NaN) behave like the default margin.
    local margin = config.options.avoid_cursor_margin
    if type(margin) ~= 'number' or margin < 0 or margin % 1 ~= 0 then
      margin = config.defaults.avoid_cursor_margin
    end
    local cursor_row = cursor_screen_row()
    local top = vim.api.nvim_win_get_position(win)[1]
    if
      cursor_row
      and top - margin <= cursor_row
      and cursor_row <= top + placement.height - 1 + margin
    then
      if avoid == 'hide' then
        -- Close before painting, so the float never shows this render's
        -- text. Arm the timer after hide(): its generation bump would
        -- discard an earlier arm, and re-arming keeps the hidden history
        -- expiring through hide_and_clear().
        M.hide()
        arm_hide_timer()
        return
      end
      ensure_window(place(width, true))
    end
  end
  -- Nvim 0.13+: nvim_buf_set_lines() takes a String directly.
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, line)
  -- fit_left() returns a suffix of text, so the byte difference is exactly
  -- what was dropped from the left.
  paint(buf, #text - #line, entry_ranges, sep_ranges, deco_ranges)
  arm_hide_timer()
end

return M
