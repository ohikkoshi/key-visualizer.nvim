-- Key capture engine.
--
-- Listens to every input key via |vim.on_key()| and keeps a display history.
-- Rendering is delegated to an optional on_update listener so this module
-- stays free of any UI dependency (setup() wires it to the overlay).
-- Input whose display text matches an options.exclude pattern is dropped
-- before it reaches the history.

local config = require('key-visualizer.config')

local M = {}

---Called with the current history (oldest first) after every captured key,
---and with nil when capturing stops. Assigned by the UI layer; the listener
---must treat the list as read-only.
---@type (fun(entries: string[]?): any)?
M.on_update = nil

---Namespace of the registered vim.on_key callback; nil while stopped.
---@type integer?
local ns_id

---Display history, oldest first.
---@type string[]
local history = {}

---Whether a coalesced render is already scheduled for this input cycle.
local render_scheduled = false

---Whether an error-triggered stop is already scheduled.
local stop_pending = false

---Whether the capture callback is currently registered.
---@return boolean
function M.is_enabled()
  return ns_id ~= nil
end

---Current display history, oldest first (a copy).
---@return string[]
function M.get_history()
  local copy = {}
  for i = 1, #history do
    copy[i] = history[i]
  end
  return copy
end

---Drop the display history while capture keeps running. Used by the
---idle-hide path (window.on_idle_hide): that path hides the overlay
---itself, so the listener is not notified. A render already scheduled for
---a key typed around the timer expiry reads the live (now empty) list and
---hides too; that one key is not displayed, the input itself is unaffected.
function M.clear_history()
  history = {}
end

---Append one entry and notify the listener via vim.schedule (UI code must not
---run inside on_key). Keys of one input cycle coalesce into a single render.
---@param entry string Textual form of the captured input.
local function record(entry)
  table.insert(history, entry)
  -- type() guard: direct writes into config.options bypass validation.
  local max_keys = config.options.max_keys
  if type(max_keys) ~= 'number' then
    max_keys = config.defaults.max_keys
  end
  local limit = math.max(1, max_keys)
  while #history > limit do
    table.remove(history, 1)
  end
  if M.on_update and not render_scheduled then
    render_scheduled = true
    vim.schedule(function()
      render_scheduled = false
      -- Read the live listener and history: covers keys recorded after
      -- scheduling, and skips a listener cleared in the meantime.
      local listener = M.on_update
      if listener then
        listener(history)
      end
    end)
  end
end

---Lowercase single-letter modifier combos (<C-A> -> <C-a>), the
---conventional form used in docs and mappings.
---@param s string Output of keytrans().
---@return string
local function prettify(s)
  return (
    s:gsub('<([CMD])%-(%u)>', function(mod, letter)
      return '<' .. mod .. '-' .. letter:lower() .. '>'
    end)
  )
end

---Whether the entry's display text matches one of the exclude patterns.
---No per-key pcall: a malformed pattern (via direct writes) raises into
---on_key's pcall, which stops capture and notifies.
---@param entry string Display text (prettified keytrans output).
---@return boolean
local function is_excluded(entry)
  for _, pattern in ipairs(config.options.exclude) do
    if entry:find(pattern) then
      return true
    end
  end
  return false
end

---|vim.on_key()| callback. Errors are caught so they are reported once and
---capture stops, instead of an error on every key.
---@param key string The input after mappings were applied.
---@param typed string The input before mappings were applied (raw input).
---@return nil
local function on_key(key, typed)
  local ok, err = pcall(function()
    local raw = config.options.show == 'key' and key or typed
    -- Empty for non-typed input (e.g. the tail of a mapping expansion).
    if raw == '' then
      return
    end
    local entry = prettify(vim.fn.keytrans(raw))
    -- Excluded input neither repaints, extends the hide timer, nor uses a
    -- max_keys slot.
    if is_excluded(entry) then
      return
    end
    record(entry)
  end)
  if not ok and not stop_pending then
    -- Deregistering here would re-enter the on_key dispatch; schedule it.
    stop_pending = true
    vim.schedule(function()
      stop_pending = false
      vim.notify(
        'key-visualizer: key handler error, capture stopped: ' .. tostring(err),
        vim.log.levels.ERROR
      )
      M.stop()
    end)
  end
  -- Returning nil leaves the input untouched (returning "" would discard it).
  return nil
end

---Start capturing input. No-op when already enabled.
---@return boolean changed true when the capture was newly enabled
function M.start()
  if M.is_enabled() then
    return false
  end
  ns_id = vim.on_key(on_key)
  return true
end

---Stop capturing and drop the history. No-op when already disabled.
---@return boolean changed true when the capture was newly disabled
function M.stop()
  if not M.is_enabled() then
    return false
  end
  vim.on_key(nil, ns_id)
  ns_id = nil
  history = {}
  if M.on_update then
    M.on_update(nil)
  end
  return true
end

---Toggle capturing.
---@return boolean enabled The resulting state
function M.toggle()
  if M.is_enabled() then
    M.stop()
    return false
  end
  M.start()
  return true
end

return M
