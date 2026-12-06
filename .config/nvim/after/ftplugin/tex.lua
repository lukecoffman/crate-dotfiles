-- ~/.config/nvim/after/ftplugin/tex.lua

--------------------------------------------------------------------------------
-- Math-zone detection
--------------------------------------------------------------------------------

local function in_mathzone()
  return vim.fn.exists("*vimtex#syntax#in_mathzone") == 1
    and vim.fn["vimtex#syntax#in_mathzone"]() == 1
end

--------------------------------------------------------------------------------
-- Insert-mode script helpers: _ -> _{}, ^ -> ^{}
--------------------------------------------------------------------------------

local function next_char()
  local col = vim.fn.col(".")
  local line = vim.fn.getline(".")
  return line:sub(col, col)
end

local function should_expand_script()
  if not in_mathzone() then
    return false
  end

  local char = next_char()

  -- Do not expand if the next character is already part of a subscript/superscript target.
  return not char:match("[%w_{]")
end

vim.keymap.set("i", "_", function()
  if should_expand_script() then
    return "_{}<Left>"
  end

  return "_"
end, {
  buffer = true,
  expr = true,
  replace_keycodes = true,
  desc = "TeX subscript braces",
})

vim.keymap.set("i", "^", function()
  if should_expand_script() then
    return "^{}<Left>"
  end

  return "^"
end, {
  buffer = true,
  expr = true,
  replace_keycodes = true,
  desc = "TeX superscript braces",
})

--------------------------------------------------------------------------------
-- Visual-mode math wrappers
--------------------------------------------------------------------------------

local function visual_wrap_math(left, right)
  if not in_mathzone() then
    vim.notify("Not in a TeX math zone", vim.log.levels.WARN)
    return
  end

  -- Preserve unnamed register.
  local old_reg = vim.fn.getreg('"')
  local old_regtype = vim.fn.getregtype('"')

  -- Yank visual selection into temporary register z.
  vim.cmd([[normal! "zy]])
  local text = vim.fn.getreg("z")

  -- Replace selected text with wrapped text.
  vim.fn.setreg("z", left .. text .. right)
  vim.cmd([[normal! gv"zp]])

  -- Restore unnamed register.
  vim.fn.setreg('"', old_reg, old_regtype)
end

vim.keymap.set("v", "<leader>mk", function()
  visual_wrap_math("\\ket{", "}")
end, { buffer = true, desc = "Math wrap selection in \\ket{}" })

vim.keymap.set("v", "<leader>mb", function()
  visual_wrap_math("\\bra{", "}")
end, { buffer = true, desc = "Math wrap selection in \\bra{}" })

vim.keymap.set("v", "<leader>mp", function()
  visual_wrap_math("\\paren{", "}")
end, { buffer = true, desc = "Math wrap selection in \\paren{}" })

vim.keymap.set("v", "<leader>mB", function()
  visual_wrap_math("\\brak{", "}")
end, { buffer = true, desc = "Math wrap selection in \\brak{}" })

vim.keymap.set("v", "<leader>ma", function()
  visual_wrap_math("\\abs{", "}")
end, { buffer = true, desc = "Math wrap selection in \\abs{}" })

vim.keymap.set("v", "<leader>mn", function()
  visual_wrap_math("\\norm{", "}")
end, { buffer = true, desc = "Math wrap selection in \\norm{}" })

vim.keymap.set("v", "<leader>ms", function()
  visual_wrap_math("\\sqrt{", "}")
end, { buffer = true, desc = "Math wrap selection in \\sqrt{}" })

vim.keymap.set("v", "<leader>mt", function()
  visual_wrap_math("\\tr{", "}")
end, { buffer = true, desc = "Math wrap selection in \\tr{}" })
