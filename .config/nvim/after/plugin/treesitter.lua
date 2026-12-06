-- ~/.config/nvim/after/plugin/treesitter.lua

local ok, treesitter = pcall(require, "nvim-treesitter")

if not ok then
  vim.notify(
    "nvim-treesitter could not be loaded",
    vim.log.levels.WARN
  )
  return
end

-------------------------------------------------------------------------------
-- Verify that the new main-branch API is installed
-------------------------------------------------------------------------------

if type(treesitter.install) ~= "function" then
  vim.notify(
    table.concat({
      "The installed nvim-treesitter does not provide the main-branch API.",
      "Set branch = 'main' in the Lazy plugin specification,",
      "then reinstall nvim-treesitter.",
    }, "\n"),
    vim.log.levels.ERROR
  )
  return
end

-------------------------------------------------------------------------------
-- Core setup
-------------------------------------------------------------------------------

treesitter.setup({
  install_dir = vim.fn.stdpath("data") .. "/site",
})

-------------------------------------------------------------------------------
-- Parsers
-------------------------------------------------------------------------------

local parsers = { "lua", "vim", "vimdoc", "query", "markdown", "markdown_inline", "latex", "yaml", "bibtex" }

-- Asynchronous and a no-op for parsers that are already installed.
treesitter.install(parsers)

-------------------------------------------------------------------------------
-- Markdown fence aliases
-------------------------------------------------------------------------------

local language_aliases = {
  dataviewjs = "javascript",

  js = "javascript",
  jsx = "javascript",
  ts = "typescript",
  py = "python",
  sh = "bash",
  shell = "bash",
}

for fence_name, parser_name in pairs(language_aliases) do
  vim.treesitter.language.register(parser_name, { fence_name })
end

-------------------------------------------------------------------------------
-- Enable Treesitter highlighting
-------------------------------------------------------------------------------

local highlight_group = vim.api.nvim_create_augroup(
  "UserTreesitterHighlight",
  { clear = true }
)

vim.api.nvim_create_autocmd("FileType", {
  group = highlight_group,
  pattern = {
    "lua",
    "vim",
    "markdown",
    "markdown_inline",
    "yaml",
    "bash",
    "python",
    "julia",
    "javascript",
    "typescript",
    "json",
    "toml",
    "c",
    "cpp",
  },
  callback = function(event)
    pcall(vim.treesitter.start, event.buf)
  end,
})
