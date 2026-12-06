-- ~/.config/nvim/after/plugin/autopairs.lua

local ok_npairs, npairs = pcall(require, "nvim-autopairs")
if not ok_npairs then
  return
end

local ok_rule, Rule = pcall(require, "nvim-autopairs.rule")
if not ok_rule then
  return
end

local ok_cond, cond = pcall(require, "nvim-autopairs.conds")
if not ok_cond then
  return
end

npairs.setup({
  check_ts = true,
  enable_check_bracket_line = true,
})

npairs.add_rules({
  -- In TeX: $ -> $|$
  Rule("$", "$", { "tex", "latex" })
    :with_pair(cond.not_before_regex("\\"))
    :with_move(cond.none()),

  -- In TeX: \( -> \(|\)
  Rule("\\(", "\\)", { "tex", "latex" }),

  -- In TeX: \[ -> \[|\]
  Rule("\\[", "\\]", { "tex", "latex" }),
})
