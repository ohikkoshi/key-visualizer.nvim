if vim.g.loaded_key_visualizer then
  return
end
vim.g.loaded_key_visualizer = true

vim.api.nvim_create_user_command('KeyVisualizer', function(opts)
  require('key-visualizer').command(opts.args == '' and 'toggle' or opts.args)
end, {
  desc = 'Visualize key presses in a floating overlay',
  nargs = '?',
  complete = function(arglead, _cmdline, _cursorpos)
    local matches = {}
    for _, action in ipairs({ 'start', 'stop', 'toggle' }) do
      if action:sub(1, #arglead) == arglead then
        table.insert(matches, action)
      end
    end
    return matches
  end,
})
