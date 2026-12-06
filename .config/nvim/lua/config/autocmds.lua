-- Enable spell checking for LaTeX files
--vim.api.nvim_create_autocmd("FileType", {
--  pattern = { "tex", "plaintex" },
--  callback = function()
--    vim.opt_local.spell = true
--    vim.opt_local.spelllang = { "en_us" }  -- or "en_gb", or { "en_us", "de" }, etc.
--  end,
--})

