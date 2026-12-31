local config = require('key-visualizer.config')
local keys = require('key-visualizer.keys')
local window = require('key-visualizer.window')

local M = {}

---@type boolean Whether setup() has run (drives auto-setup from the command).
local configured = false

---Sets up key-visualizer.nvim.
---@param opts KeyVisualizerConfig? User configuration merged on top of the defaults
function M.setup(opts)
  local was_configured = configured
  config.setup(opts)
  configured = true
  -- keys.record defers renders, so one can land after a mode change: a
  -- render into a display-disabled mode hides via hide_and_clear() instead.
  -- No is_visible() guard here (unlike the ModeChanged autocmd): clearing
  -- pending entries on entering a disabled mode matches the documented
  -- clear semantics even while the overlay is hidden; requiring
  -- visibility would let the recorded mode-switch key survive in the
  -- history and resurface on a later render.
  keys.on_update = function(entries)
    if entries ~= nil and keys.mode_excluded(vim.api.nvim_get_mode().mode) then
      window.hide_and_clear()
      return
    end
    window.render(entries)
  end
  -- Overlay hides (idle-timer expiry or entering a display-disabled mode)
  -- clear the key history through this listener; window.lua checks
  -- options.clear_on_hide before firing it.
  window.on_hide = keys.clear_history
  -- Reposition a visible overlay on grid changes (a hidden one stays
  -- hidden); the repaint intentionally re-arms the hide timer.
  local group = vim.api.nvim_create_augroup('key-visualizer', { clear = true })
  vim.api.nvim_create_autocmd('VimResized', {
    group = group,
    desc = 'Reposition the key-visualizer overlay for the new grid size',
    callback = function()
      -- A disabled mode never shows the overlay, so neither may a resize
      -- repaint it (with clear_on_hide = false the old entries survive).
      if window.is_visible() and not keys.mode_excluded(vim.api.nvim_get_mode().mode) then
        window.render(keys.get_history())
      end
    end,
  })
  -- Keys typed in a mode listed in options.exclude_mode are not recorded
  -- (keys.on_key); entering such a mode also hides an already visible
  -- overlay right away, mirroring the idle-hide clear semantics.
  -- ModeChanged fires after the new mode is active, so nvim_get_mode()
  -- here returns the mode just entered.
  vim.api.nvim_create_autocmd('ModeChanged', {
    group = group,
    pattern = '*',
    desc = 'Hide the key-visualizer overlay when a display-disabled mode is entered',
    callback = function()
      if window.is_visible() and keys.mode_excluded(vim.api.nvim_get_mode().mode) then
        window.hide_and_clear()
      end
    end,
  })
  if config.options.enabled then
    keys.start()
  elseif was_configured then
    -- Stop a capture started earlier; the first setup() leaves it alone.
    keys.stop()
  end
end

---Entry point for :KeyVisualizer. Runs setup() with defaults when the user
---has not configured the plugin.
---@param action 'start'|'stop'|'toggle'
function M.command(action)
  if action ~= 'start' and action ~= 'stop' and action ~= 'toggle' then
    -- Plain error message instead of a Lua traceback.
    local msg = ("key-visualizer: unknown action '%s' (expected start|stop|toggle)"):format(action)
    vim.api.nvim_echo({ { msg .. '\n', 'ErrorMsg' } }, false, {})
    return
  end
  if not configured then
    M.setup()
  end
  if action == 'start' then
    keys.start()
  elseif action == 'stop' then
    keys.stop()
  else
    keys.toggle()
  end
end

return M
