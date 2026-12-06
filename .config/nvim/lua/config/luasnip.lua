-- lua/config/luasnip.lua

local ok, ls = pcall(require, "luasnip")
if not ok then
  return
end

ls.config.set_config({
  history = true,
  updateevents = "TextChanged,TextChangedI",
  delete_check_events = "TextChanged,InsertLeave",
  enable_autosnippets = true,
})

-- Load VSCode-style snippets from friendly-snippets, but skip TeX
-- so they do not conflict with your custom LaTeX snippets.
require("luasnip.loaders.from_vscode").lazy_load({
  ignore_filetypes = { "tex", "latex" },
})

-- Load custom Lua snippets from ~/.config/nvim/lua/snippets/*
require("luasnip.loaders.from_lua").lazy_load({
  paths = vim.fn.stdpath("config") .. "/lua/snippets",
})
