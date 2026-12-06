local ok, telescope = pcall(require, "telescope")
if not ok then return end

local actions = require("telescope.actions")

telescope.setup({
  defaults = {
    layout_strategy = "vertical",
    layout_config = {
      vertical = {
        preview_cutoff = 0,
        preview_height = 0.55,
        width = 0.95,
        height = 0.95,
        prompt_position = "bottom",
      },
      horizontal = {
        preview_cutoff = 0,
        preview_width = 0.5,
        width = 0.95,
        height = 0.95,
      },
    },
  },
})

vim.api.nvim_create_autocmd("User", {
  pattern = "TelescopePreviewerLoaded",
  callback = function()
    vim.opt_local.wrap = true
    vim.opt_local.linebreak = true
  end,
})


telescope.load_extension("project")
telescope.load_extension("ui-select")

local builtin = require("telescope.builtin")
vim.keymap.set("n", "<leader>pf", builtin.find_files, {})
vim.keymap.set("n", "<leader>ps", function()
  builtin.grep_string({ search = vim.fn.input("Grep > ") })
end)
vim.keymap.set("n", "<leader>fs", function()
  require("telescope.builtin").live_grep({
    search_dirs = { vim.fn.expand("%:p") },
  })
end)


vim.keymap.set("n", "<leader>pp", "<cmd>Telescope project<cr>", { desc = "Find project" })
vim.keymap.set("n", "<leader>sf", "<cmd>Telescope heading<cr>", { desc = "Find project" })

