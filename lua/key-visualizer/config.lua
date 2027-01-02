---User-facing configuration: every field optional; setup() merges it over
---the defaults, and the fully-populated result is typed as
---KeyVisualizerOptions below.
---@class KeyVisualizerConfig
---@field show? "typed"|"key" Which input to display: the raw typed keys, or the keys after mappings were applied
---@field max_keys? integer Maximum number of entries kept in the history (oldest are dropped)
---@field hide_after? integer Milliseconds without input before the overlay hides; <= 0 keeps it visible
---@field clear_on_hide? boolean Clear the history when the idle-hide timer hides the overlay
---@field position? "bottom-right"|"bottom-left"|"bottom-center"|"top-right"|"top-left"|"top-center" Overlay anchor in the editor window
---@field offset? { row: integer, col: integer } Shift from the anchor; +row down, +col right
---@field avoid_cursor? "none"|"opposite"|"hide" Reaction while the cursor is on or near the overlay's rows: keep the position, move to the opposite vertical edge, or hide the overlay
---@field avoid_cursor_margin? integer Rows above and below the overlay's drawn rows that still count as a cursor collision (with avoid_cursor "opposite" or "hide")
---@field border? string Floating border style (see |nvim_open_win()|)
---@field zindex? integer Stacking order of the overlay
---@field separator? string Separator placed between entries
---@field item_separator? { left: string, right: string } Text wrapped around each entry's left and right side
---@field enabled? boolean Start visualizing right away in setup()
---@field exclude_keys? string[] Lua patterns hiding every entry whose display text contains one
---@field exclude_mode? string[] Mode chars ("n", "v", ...) whose input is not displayed

---Resolved configuration: every field present (the defaults plus the
---setup() merge cover all of them), so readers of M.options — field types
---mirroring KeyVisualizerConfig without the optionality — need no nil
---guards.
---@class KeyVisualizerOptions
---@field show "typed"|"key"
---@field max_keys integer
---@field hide_after integer
---@field clear_on_hide boolean
---@field position "bottom-right"|"bottom-left"|"bottom-center"|"top-right"|"top-left"|"top-center"
---@field offset { row: integer, col: integer }
---@field avoid_cursor "none"|"opposite"|"hide"
---@field avoid_cursor_margin integer
---@field border string
---@field zindex integer
---@field separator string
---@field item_separator { left: string, right: string }
---@field enabled boolean
---@field exclude_keys string[] Lua patterns matched against the displayed entry text
---@field exclude_mode string[] Mode chars with display disabled (empty: every mode shows)

local M = {}

---@type KeyVisualizerOptions
M.defaults = {
  show = 'typed',
  max_keys = 10,
  hide_after = 1500,
  clear_on_hide = true,
  position = 'bottom-center',
  offset = { row = 0, col = 0 },
  avoid_cursor = 'none',
  avoid_cursor_margin = 3,
  border = 'rounded',
  zindex = 200,
  separator = ' ',
  item_separator = { left = '', right = '' },
  -- Substrings of the mouse key codes (keytrans form): <LeftMouse> and its
  -- numbered/modifier variants, <LeftDrag>, <LeftRelease>, <MouseMove>,
  -- <ScrollWheelUp> and variants. Patterns apply to the whole rendered
  -- entry, so an entry with any mouse key mixed into a batch is hidden too.
  exclude_keys = { 'Mouse', 'Drag', 'Release', 'ScrollWheel' },
  -- Mode chars matched against the first character of the current mode()
  -- string (line/block visual normalize to "v", block select to "s").
  -- See the MODES table below for the accepted chars.
  exclude_mode = {},
  enabled = false,
}

---Positions accepted by options.position; a typo would otherwise be treated
---as bottom-center silently by the anchor matching in the UI layer.
local POSITIONS = {
  ['bottom-right'] = true,
  ['bottom-left'] = true,
  ['bottom-center'] = true,
  ['top-right'] = true,
  ['top-left'] = true,
  ['top-center'] = true,
}

---Reaction values accepted by options.avoid_cursor: "none" skips the
---cursor-avoidance check, "opposite" moves the overlay to the inverted
---vertical anchor on a collision, "hide" closes the overlay.
local AVOID_MODES = {
  none = true,
  opposite = true,
  hide = true,
}

---Mode chars accepted by options.exclude_mode: the family char of the
---first character of a mode() string ("n" also covers operator-pending
---"no..." and the i_CTRL-O submodes, "i" covers completion/^X, "R" is
---replace, "c" covers only the command line: the Nvim 0.13+ cmdwin and
---Ex mode are ordinary buffers, so their input goes through "n"/"i").
---Line/block visual and select normalize to "v"/"s" in keys.mode_excluded
---before the match, so the char set stays
---exactly these. Prompt modes ("r...", hit-enter/more/confirm) and the
---shell ("!") have leading chars outside this set, and vim.on_key() does
---not report their input.
local MODES = {
  n = true,
  v = true,
  s = true,
  i = true,
  R = true,
  c = true,
  t = true,
}

---Per-option value checks; each returns true when the value can be used as
---is. A false result warns and falls that option back to its default.
local validators = {
  show = function(v)
    return v == 'typed' or v == 'key'
  end,
  max_keys = function(v)
    return type(v) == 'number' and v >= 1 and v % 1 == 0
  end,
  hide_after = function(v)
    return type(v) == 'number'
  end,
  clear_on_hide = function(v)
    return type(v) == 'boolean'
  end,
  position = function(v)
    return type(v) == 'string' and POSITIONS[v] == true
  end,
  offset = function(v)
    return type(v) == 'table' and type(v.row or 0) == 'number' and type(v.col or 0) == 'number'
  end,
  avoid_cursor = function(v)
    return type(v) == 'string' and AVOID_MODES[v] == true
  end,
  avoid_cursor_margin = function(v)
    return type(v) == 'number' and v >= 0 and v % 1 == 0
  end,
  -- nvim_open_win() accepts a border style name or a border char table.
  border = function(v)
    return type(v) == 'string' or type(v) == 'table'
  end,
  -- api.txt: zindex is a positive integer.
  zindex = function(v)
    return type(v) == 'number' and v >= 1 and v % 1 == 0
  end,
  separator = function(v)
    return type(v) == 'string'
  end,
  -- Sides are optional; the setup() merge fills them. Empty means none.
  item_separator = function(v)
    return type(v) == 'table' and type(v.left or '') == 'string' and type(v.right or '') == 'string'
  end,
  enabled = function(v)
    return type(v) == 'boolean'
  end,
  -- A dense array of Lua patterns ({} disables exclusion). Each pattern is
  -- probed with find('') to reject structural errors; one that still raises
  -- later is handled by on_key's stop-and-notify path.
  exclude_keys = function(v)
    if type(v) ~= 'table' then
      return false
    end
    local n = 0
    for k, item in pairs(v) do
      if type(k) ~= 'number' or type(item) ~= 'string' then
        return false
      end
      n = n + 1
      if not pcall(string.find, '', item) then
        return false
      end
    end
    -- A sparse table would feed a nil pattern into on_key's ipairs loop.
    return n == #v
  end,
  -- A dense array of mode chars from the MODES table above ({} disables
  -- mode gating). An unknown char warns and resets the whole option,
  -- mirroring the position validator's treatment of a typo.
  exclude_mode = function(v)
    if type(v) ~= 'table' then
      return false
    end
    local n = 0
    for k, item in pairs(v) do
      if type(k) ~= 'number' or type(item) ~= 'string' or MODES[item] ~= true then
        return false
      end
      n = n + 1
    end
    -- A sparse table would feed a nil char into mode_excluded's ipairs loop.
    return n == #v
  end,
}

---Drop unknown options and reset invalid values to the defaults, warning
---about each. Border names are not checked (they vary by Neovim version);
---the UI layer falls back at render time.
---@param merged KeyVisualizerOptions
local function validate(merged)
  for key, value in pairs(merged) do
    local check = validators[key]
    if not check then
      merged[key] = nil
      vim.notify(
        ('key-visualizer: unknown option "%s" (ignored)'):format(tostring(key)),
        vim.log.levels.WARN
      )
    elseif not check(value) then
      -- deepcopy: a table fallback must not alias M.defaults.
      merged[key] = vim.deepcopy(M.defaults[key])
      vim.notify(
        ('key-visualizer: invalid option %s = %s (using default)'):format(key, vim.inspect(value)),
        vim.log.levels.WARN
      )
    end
  end
end

-- deepcopy: direct writes before setup() must not pollute M.defaults.
---@type KeyVisualizerOptions
M.options = vim.deepcopy(M.defaults)

---@param opts KeyVisualizerConfig? User configuration merged on top of M.defaults.
function M.setup(opts)
  ---@type KeyVisualizerOptions
  local merged = vim.tbl_deep_extend('force', {}, M.defaults, opts or {})
  -- exclude_keys is a list: a user table replaces the defaults wholesale (a
  -- deep merge would append, and {} could not clear them). deepcopy: must
  -- not alias the caller's table. The local helps the analyzer narrow the
  -- type.
  local exclude_keys = opts and opts.exclude_keys
  if exclude_keys ~= nil then
    merged.exclude_keys = vim.deepcopy(exclude_keys)
  end
  -- exclude_mode is a list too: a user table replaces the defaults
  -- wholesale, and deepcopy keeps it from aliasing the caller's table.
  local exclude_mode = opts and opts.exclude_mode
  if exclude_mode ~= nil then
    merged.exclude_mode = vim.deepcopy(exclude_mode)
  end
  -- deepcopy: tbl_deep_extend() may share this nested table with M.defaults
  -- or the caller's opts.
  merged.item_separator = vim.deepcopy(merged.item_separator)
  validate(merged)
  M.options = merged
end

return M
