vim.g.undotree_SetFocusWhenToggle = 1
vim.g.undotree_DiffAutoOpen =1
vim.g.undotree_DiffUpdateAfterCursorMove = 1
vim.g.undotree_CursorLine = 1

vim.keymap.set("n", "<leader>u", vim.cmd.UndotreeToggle)
