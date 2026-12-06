-- ~/.config/nvim/init.lua
vim.g.mapleader = " "
vim.g.maplocalleader = " "
vim.keymap.set({ "i", "v" }, "<C-c>", "<Esc>", { noremap = true })

-- Load all the plugins first
require("config.vimtex")
require("config.lazy")


-- Load core configs
require("config.options")
require("config.keymaps")
require("config.luasnip")
require("config.cmp")
require("config.lsp")
require("config.autocmds")


-- Load plugin configs
-- require("after.ftplugin.tex") -- Maybe this doesn't need to be loaded idk
