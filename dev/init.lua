-- Development sandbox for key-visualizer.nvim.
--
-- Run from anywhere:
--
--     nvim -u dev/init.lua

-- Make this repository the plugin root (…/dev/init.lua -> repo root).
local plugin_root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)))
vim.opt.runtimepath:prepend(plugin_root)

vim.g.mapleader = ' '
vim.opt.termguicolors = true
vim.opt.number = true

-- plugin/key-visualizer.lua is sourced from the runtimepath on startup and
-- defines :KeyVisualizer. Verify with:
--
--     :KeyVisualizer
--     :checkhealth key-visualizer
--     :h key-visualizer
--
-- Overlay configuration for the sandbox (see :h key-visualizer-config):
require('key-visualizer').setup({})
