-- after/plugin/harpoon.lua
local ok, harpoon = pcall(require, "harpoon")
if not ok then return end

harpoon:setup()

local list = harpoon:list()

-- add current file
vim.keymap.set("n", "<leader>a", function() list:add() end)

-- quick menu
vim.keymap.set("n", "<C-e>", function() harpoon.ui:toggle_quick_menu(list) end)

-- jump to slots
vim.keymap.set("n", "<C-h>", function() list:select(1) end)
vim.keymap.set("n", "<C-t>", function() list:select(2) end)
-- add more: list:select(3), list:select(4), etc.

