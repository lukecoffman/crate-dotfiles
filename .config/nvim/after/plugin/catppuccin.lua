-- ~/.config/nvim/after/plugin/catppuccin.lua
local ok, catppuccin = pcall(require, "catppuccin")
if not ok then return end

catppuccin.setup({
  flavour = "mocha",
  auto_integrations = true,
  integrations = { telescope = true, treesitter = true, flash = true },
})

vim.cmd.colorscheme("catppuccin")
