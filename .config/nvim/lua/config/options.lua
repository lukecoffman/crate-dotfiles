-- ~/.config/nvim/lua/config/options.lua

-- enable line numbers in netrw
vim.api.nvim_create_autocmd("FileType", {
  pattern = "netrw",
  callback = function()
    vim.wo.number = true
    vim.wo.relativenumber = true
  end,
})
-- keep current working dir with view in netrw
vim.g.netrw_keepdir = 0

-- highlight marked files in netrw
vim.api.nvim_create_autocmd("FileType", {
  pattern = "netrw",
  callback = function()
    vim.cmd("hi! link netrwMarkFile Search")
  end,
})


-- Numbers
vim.opt.number = true
vim.opt.relativenumber = true
vim.opt.incsearch = true
vim.opt.scrolloff = 10
vim.opt.updatetime = 50

-- Wrapping & Spacing
vim.opt.tabstop = 2 -- number of spaces for tab
vim.opt.shiftwidth = 2 -- number of spaces for auto-indent
vim.opt.expandtab = true -- convert tab to spaces
vim.opt.wrap = true
vim.opt.linebreak = true
vim.opt.breakindent = true
--vim.opt.breakindentopt = "shift:2"   -- indent wrapped lines a bit
--vim.opt.showbreak = "↳ "             -- prefix shown on wrapped lines (optional)

-- Colors
vim.opt.termguicolors = true

-- Errors are red text and red underline


-- Enable persistent undo (safe version)
local undodir = vim.fn.stdpath("state") .. "/undo"  -- no trailing slashes here
vim.fn.mkdir(undodir, "p")                          -- create the folder if needed
vim.opt.undodir  = undodir .. "//"                  -- add // only when assigning to the option
vim.opt.undofile = true
