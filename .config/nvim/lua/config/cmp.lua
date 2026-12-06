local cmp = require("cmp")
local luasnip = require("luasnip")

-- Load vscode-style snippets (friendly-snippets)
require("luasnip.loaders.from_vscode").lazy_load({
  ignore_filetypes = { "tex", "latex" },
})

cmp.setup({
  snippet = {
    expand = function(args)
      luasnip.lsp_expand(args.body)
    end,
  },

  mapping = cmp.mapping.preset.insert({
    ["<C-Space>"] = cmp.mapping.complete(),
    ["<C-e>"] = cmp.mapping.abort(),

    ["<Tab>"] = cmp.mapping(function(fallback)
      -- If completion menu is visible, confirm the current selection
      if cmp.visible() then
        cmp.confirm({ select = true }) -- expands the snippet immediately

      -- Otherwise, if we can expand/jump a snippet, do that
      elseif luasnip.expand_or_jumpable() then
        luasnip.expand_or_jump()

      -- Fallback to normal Tab: indent, etc.
      else
        fallback()
      end
    end, { "i", "s" }),

    ["<S-Tab>"] = cmp.mapping(function(fallback)
      if cmp.visible() then
        cmp.select_next_item() -- keeps your original behavior: cycle DOWN

      elseif luasnip.jumpable(-1) then
        luasnip.jump(-1)

      else
        fallback()
      end
    end, { "i", "s" }),
  }),

  sources = {
    { name = "nvim_lsp" },
    { name = "luasnip" },
    { name = "buffer" },
    { name = "path" },
  },
})
