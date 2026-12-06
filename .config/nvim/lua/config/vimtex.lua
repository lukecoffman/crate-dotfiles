-- Vimtex settings
vim.g.vimtex_view_method = "zathura"
vim.g.vimtex_quickfix_mode = 0

vim.g.vimtex_compiler_method = 'latexmk'
vim.g.vimtex_syntax_enabled = 0

vim.g.vimtex_compiler_latexmk = {
  build_dir = 'build',
  callback = 1,
  continuous = 1,
  executable = 'latexmk',
  options = {
    '-pdf',
    '-synctex=1',
    '-interaction=nonstopmode',
  },
}

-- Stop some error flags when writing in LaTeX Files
vim.api.nvim_create_autocmd("FileType", {
  pattern = "tex",
  callback = function()
    vim.opt_local.shortmess:append("F")
  end,
})

--Vimtex TOC Mappings and Settings
vim.keymap.set("n", "<leader>tc", ":VimtexTocToggle<CR>", { desc = "Toggle VimTeX TOC" })
vim.g.vimtex_toc_config = { show_help =0, indent_levels = 1 }
--vim.g.vimtex_toc_config = {
--  split_pos = "left",   -- open on the left
--  split_width = 35,     -- width in columns
--  show_help = 0,        -- hide help text
--  help_nlines =3,
--}
