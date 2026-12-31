local M = {}

function M.check()
  vim.health.start('key-visualizer')

  local v = vim.version()
  local found = ('%d.%d.%d'):format(v.major, v.minor, v.patch or 0)
  if v.major == 0 and v.minor < 13 then
    vim.health.warn('Neovim 0.13+ is required (found ' .. found .. ')')
  else
    vim.health.ok('Neovim ' .. found)
  end
end

return M
