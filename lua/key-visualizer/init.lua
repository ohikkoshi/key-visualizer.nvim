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
  keys.on_update = window.render
  -- The idle-hide timer clears the key history through this listener;
  -- window.lua checks options.clear_on_hide before firing it.
  window.on_idle_hide = keys.clear_history
  -- Reposition a visible overlay on grid changes (a hidden one stays
  -- hidden); the repaint intentionally re-arms the hide timer.
  local group = vim.api.nvim_create_augroup('key-visualizer', { clear = true })
  vim.api.nvim_create_autocmd('VimResized', {
    group = group,
    desc = 'Reposition the key-visualizer overlay for the new grid size',
    callback = function()
      if window.is_visible() then
        window.render(keys.get_history())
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
