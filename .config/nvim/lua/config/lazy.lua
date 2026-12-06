-- ~/.config/nvim/lua/config/lazy.lua
-- Bootstrap lazy.nvim
local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
if not vim.uv.fs_stat(lazypath) then
  vim.fn.system({
    "git", "clone", "--filter=blob:none",
    "https://github.com/folke/lazy.nvim",
    lazypath,
  })
end
vim.opt.rtp:prepend(lazypath)

-- Plugin list (no configs, no keymaps)
require("lazy").setup({

  -- Core dependencies
  { "nvim-lua/plenary.nvim", lazy = true },
  
  -- Completion engine
  {
	  "hrsh7th/nvim-cmp",
	  dependencies = {
		  -- LSP completion
		  "hrsh7th/cmp-nvim-lsp",

		  -- Snippet support
		  "L3MON4D3/LuaSnip",
      "saadparwaiz1/cmp_luasnip",

      -- Optional, but highly recommended: pre-written snippets
      "rafamadriz/friendly-snippets",
      {"windwp/nvim-autopairs", event = "InsertEnter"},

		  -- Extra completion sources (optional)
		  "hrsh7th/cmp-buffer",
		  "hrsh7th/cmp-path",
	  }
  },
  -- Ltex Extras
  -- Theme
  { "catppuccin/nvim", name = "catppuccin", priority = 1000},

  -- Telescope (fuzzy finder)
  { "nvim-telescope/telescope.nvim", dependencies = { "nvim-lua/plenary.nvim" } },
  { "nvim-telescope/telescope-project.nvim", dependencies = { "nvim-telescope/telescope.nvim" } },
  { "nvim-telescope/telescope-ui-select.nvim", dependencies = { "nvim-telescope/telescope.nvim" } },
  { "crispgm/telescope-heading.nvim", dependencies = {"nvim-telescope/telescope.nvim"} },

  -- Treesitter (syntax & indent)
  { "nvim-treesitter/nvim-treesitter", branch = "main", lazy=false },

  -- Treesitter-context (sticky code context)
  { "nvim-treesitter/nvim-treesitter-context", dependencies = { "nvim-treesitter/nvim-treesitter" } },

  -- Fugitive (Git integration)
  { "tpope/vim-fugitive" },

  -- JJ Plugin

  -- VimTeX (LaTeX)
  { "lervag/vimtex" },

  -- Zotcite (Zotero integration)
--  { "jalvesaq/zotcite", dependencies = { "nvim-telescope/telescope.nvim", "nvim-treesitter/nvim-treesitter" } },

  -- Harpoon 2 (quick file navigation)
  { "ThePrimeagen/harpoon", branch = "harpoon2", dependencies = { "nvim-lua/plenary.nvim" } },
  -- Flash configuration (TODO: Move to seperate lua file)
  {
    "folke/flash.nvim",
    event = "VeryLazy",
    opts = {},
    keys = {
      {
        "s",
        mode = { "n", "x", "o" },
        function()
          require("flash").jump()
        end,
        desc = "Flash jump",
      },
      {
        "S",
        mode = { "n", "x", "o" },
        function()
          require("flash").treesitter()
        end,
        desc = "Flash Treesitter",
      },
      {
        "r",
        mode = "o",
        function()
          require("flash").remote()
        end,
        desc = "Remote Flash",
      },
      {
        "R",
        mode = { "o", "x" },
        function()
          require("flash").treesitter_search()
        end,
        desc = "Treesitter Search",
      },
    },
  },
  -- TMux Nagivation
  { "christoomey/vim-tmux-navigator" },

  { "mbbill/undotree" },
  -- Alpha (simple welcome page plugin)
  {'goolord/alpha-nvim',
  config = function ()
    require'alpha'.setup(require'alpha.themes.dashboard'.config)
  end
  },
--  {"chentoast/marks.nvim"},

  { 'nvim-lualine/lualine.nvim', dependencies = { 'nvim-tree/nvim-web-devicons' }},

  -- Atomic writing graph workspace (local development plugin).
  -- <leader>g toggles graph <-> atom; see ~/Documents/atomic-writing/README.md
  {
    dir = vim.fn.stdpath("data") .. "/atomic-writing",
    name = "atomic-writing",
    config = function()
      require("atomic.backend").cmd = { vim.fn.stdpath("data") .. "/atomic-writing/atom" }
      require("atomic").setup({ toggle = "<leader>g" })
    end,
  },
}, {
  ui = { border = "single" },
  checker = { enabled = false },
})

