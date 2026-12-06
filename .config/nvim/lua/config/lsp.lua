-- Use the Arch texlab executable when it is installed.
if vim.fn.executable("texlab") == 1 then
  vim.lsp.config("texlab", {
    cmd = { "texlab" },
    capabilities = require("cmp_nvim_lsp").default_capabilities(),
    filetypes = { "tex", "plaintex", "bib" },
    root_markers = { ".latexmkrc", "latexmkrc", ".git" },
    settings = { texlab = { build = { onSave = false } } },
  })
  vim.lsp.enable("texlab")
end
