vim.g.zotex_bib_path = vim.fn.expand("~/Zotero/ZoteroAutoExport.bib")
-- vim.g.zotex_project_bib = vim.fn.getcwd() .. "/main.bib"
vim.g.zotex_template = "~\\cite{%s}"

-- Ensure zotex module is loaded when the command is used
vim.api.nvim_create_user_command("ZotexInfo", function()
  require("zotex").info()
end, { desc = "Show Zotex resolved paths and config" })

vim.api.nvim_create_user_command("ZotexCite", function()
  require("zotex").pick()
end, { desc = "Insert Zotero citation" })


vim.keymap.set("n", "<leader>zc", function()
  package.loaded["zotex"] = nil
  require("zotex").pick()
end, { desc = "Zotero → LaTeX citation" })
