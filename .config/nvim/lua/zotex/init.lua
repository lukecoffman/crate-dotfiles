-- ~/.config/nvim/lua/zotex/init.lua

local pickers = require("telescope.pickers")
local finders = require("telescope.finders")
local conf = require("telescope.config").values
local actions = require("telescope.actions")
local action_state = require("telescope.actions.state")
local previewers = require("telescope.previewers")

local M = {}

-- Highlight groups for the Telescope results line
pcall(vim.api.nvim_set_hl, 0, "ZotexYear", { link = "Number" })
pcall(vim.api.nvim_set_hl, 0, "ZotexAuthor", { link = "Identifier" })
pcall(vim.api.nvim_set_hl, 0, "ZotexTitle", { link = "String" })

-- -----------------------
-- helpers
-- -----------------------

local function err(msg)
  vim.notify(
    "Zotex: " .. msg,
    vim.log.levels.ERROR,
    { timeout = 6000 } -- stays visible longer for errors
  )
end

local function info(msg)
  vim.notify(
    "Zotex: " .. msg,
    vim.log.levels.INFO,
    { timeout = 3000 } -- quick confirmation, doesn't interrupt typing
  )
end

local function file_must_exist(path, label)
  if not path or path == "" then
    err(label .. " path is empty")
    return false
  end
  if vim.fn.filereadable(path) ~= 1 then
    err(label .. " not readable: " .. path)
    return false
  end
  return true
end

local function normalize_for_search(s)
  s = s or ""
  s = s:gsub("[{}]", " ")
  s = s:gsub("\\%a+%s*", " ")
  s = s:gsub("%s+", " ")
  return s:lower()
end

-- Strip braces + normalize spacing for DISPLAY ONLY
local function clean_display(s)
  if not s then
    return ""
  end
  s = s:gsub("[{}]", "")
  s = s:gsub("%s+", " ")
  return vim.trim(s)
end

local function first_author(author)
  if not author or author == "" then
    return "Unknown"
  end
  local a = author:gsub("\n", " ")
  a = a:match("^(.-)%s+and%s+") or a
  return clean_display(a)
end

local function trunc(s, n)
  s = s or ""
  if #s <= n then
    return s
  end
  return s:sub(1, n - 1) .. "…"
end

local function buffer_dir()
  local dir = vim.fn.expand("%:p:h")
  if not dir or dir == "" then
    return nil
  end
  return dir
end

-- Default: main.bib next to current buffer
local function buffer_project_bib()
  local dir = buffer_dir()
  if not dir then
    return nil
  end
  return dir .. "/main.bib"
end

local function resolve_bib_path_from_tex_arg(arg, dir)
  arg = vim.trim(arg or "")
  if arg == "" then
    return nil
  end

  -- If multiple items: \bibliography{a,b} -> take first
  local first = arg:match("^%s*([^,%s]+)") or arg
  first = vim.trim(first)

  if not first:match("%.bib$") then
    first = first .. ".bib"
  end

  if first:sub(1, 1) ~= "/" then
    if not dir then
      return nil
    end
    return dir .. "/" .. first
  end

  return first
end

-- Scan current TeX buffer for \addbibresource{...} or \bibliography{...}
local function detect_project_bib_from_tex()
  local dir = buffer_dir()
  if not dir then
    return nil
  end

  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)

  -- Prefer biblatex
  for _, line in ipairs(lines) do
    local arg = line:match("\\addbibresource%s*%b{}")
    if arg then
      local inner = arg:match("%b{}")
      if inner then
        inner = inner:sub(2, -2)
        local p = resolve_bib_path_from_tex_arg(inner, dir)
        if p then
          return p
        end
      end
    end
  end

  -- Classic BibTeX
  for _, line in ipairs(lines) do
    local arg = line:match("\\bibliography%s*%b{}")
    if arg then
      local inner = arg:match("%b{}")
      if inner then
        inner = inner:sub(2, -2)
        local p = resolve_bib_path_from_tex_arg(inner, dir)
        if p then
          return p
        end
      end
    end
  end

  return nil
end

-- -----------------------
-- parse exported bib
-- -----------------------

local function parse_bib(path)
  local lines = vim.fn.readfile(path)
  local text = table.concat(lines, "\n")

  local entries = {}

  for raw, entry_type, key, body in text:gmatch("(@(%w+)%s*{%s*([^,]+)%s*,(.-)\n}%s*)") do
    local fields = {}

    -- { ... } values
    for k, v in body:gmatch("(%w+)%s*=%s*[{](.-)[}],?%s*\n") do
      fields[k:lower()] = v
    end
    -- " ... " values
    for k, v in body:gmatch('(%w+)%s*=%s*"(.-)",?%s*\n') do
      fields[k:lower()] = v
    end
    -- Bare values like: year = 2025, month = oct,
    for k, v in body:gmatch("(%w+)%s*=%s*([^,\n]+),?%s*\n") do
      local vv = vim.trim(v)
      if not vv:match("^%{") and not vv:match('^"') then
        fields[k:lower()] = vv
      end
    end

    local title = fields.title or ""
    local author = fields.author or ""
    local year_raw = fields.year or ""
    local year_4 = tostring(year_raw):match("%d%d%d%d") or ""
    local year_num = tonumber(year_4) or 0
    local year_disp = (year_4 ~= "" and year_4 or "n.d.")

    table.insert(entries, {
      raw = raw,
      entry_type = entry_type,
      key = vim.trim(key),
      title = title,
      author = author,
      year = year_disp,
      year_num = year_num,
      search = normalize_for_search(table.concat({ key, title, author, year_disp }, " ")),
    })
  end

  table.sort(entries, function(a, b)
    return (a.year_num or 0) > (b.year_num or 0)
  end)

  return entries
end

-- -----------------------
-- insertion + project bib management
-- -----------------------

local function insert_citation(keys_csv, template)
  template = template or "\\cite{%s}"
  local citation = string.format(template, keys_csv)

  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local line = vim.api.nvim_get_current_line()
  local before = line:sub(1, col)
  local after = line:sub(col + 1)

  vim.api.nvim_set_current_line(before .. citation .. after)
  vim.api.nvim_win_set_cursor(0, { row, col + #citation })
end

local function project_has_key(project_bib_path, key)
  local content = table.concat(vim.fn.readfile(project_bib_path), "\n")
  local pat = "@%w+%s*{%s*" .. vim.pesc(key) .. "%s*,"
  return content:find(pat) ~= nil
end

local function ensure_in_project_bib(project_bib_path, entry)
  if not file_must_exist(project_bib_path, "Project bib") then
    return nil, "missing_project_bib"
  end

  if project_has_key(project_bib_path, entry.key) then
    return false, nil
  end

  -- Single blank line between entries
  local raw_lines = vim.split(entry.raw, "\n", { plain = true, trimempty = false })
  table.insert(raw_lines, "")
  vim.fn.writefile(raw_lines, project_bib_path, "a")

  return true, nil
end

-- -----------------------
-- telescope previewer
-- -----------------------

local function make_previewer()
  return previewers.new_buffer_previewer({
    title = "BibTeX preview",
    define_preview = function(self, entry)
      local e = entry.value
      local header = {
        ("Key:    %s"):format(e.key),
        ("Type:   %s"):format(e.entry_type),
        ("Year:   %s"):format(e.year),
        ("Author: %s"):format(clean_display(e.author)),
        ("Title:  %s"):format(clean_display(e.title)),
        "",
        "----",
        "",
      }

      local raw_lines = vim.split(e.raw or "", "\n", { plain = true })
      vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, vim.list_extend(header, raw_lines))

      -- Use syntax highlighting only so VimTeX does not treat the Telescope
      -- preview as a real project bibliography buffer.
      vim.bo[self.state.bufnr].filetype = ""
      vim.api.nvim_buf_call(self.state.bufnr, function()
        vim.cmd("setlocal syntax=bib")
      end)
    end,
  })
end

-- -----------------------
-- Public API
-- -----------------------

function M.pick(opts)
  opts = opts or {}

  local bib_path = opts.bib_path or vim.g.zotex_bib_path
  local template = opts.template or vim.g.zotex_template or "\\cite{%s}"

  local project_bib =
    opts.project_bib
    or vim.g.zotex_project_bib
    or detect_project_bib_from_tex()
    or buffer_project_bib()

  if not bib_path or bib_path == "" then
    err("set g:zotex_bib_path (path to exported BetterBibTeX .bib)")
    return
  end
  if not file_must_exist(bib_path, "Exported Zotero bib") then
    return
  end

  if not project_bib then
    err("cannot determine project bib (save the buffer first)")
    return
  end
  if not file_must_exist(project_bib, "Project bib") then
    err("project bib must exist (won't create it): " .. project_bib)
    return
  end

  local entries = parse_bib(bib_path)
  local previewer = make_previewer()

  pickers.new(opts, {
    prompt_title = "Zotero (.bib)",
    finder = finders.new_table({
      results = entries,
      entry_maker = function(e)
        local year = string.format("%4s", e.year)
        local author = string.format("%-26s", trunc(first_author(e.author), 26))
        local title = clean_display(e.title)

        local line = year .. "   " .. author .. "  " .. title

        local hl = {
          { { 0, 4 }, "ZotexYear" },
          { { 7, 33 }, "ZotexAuthor" },
          { { 35, #line }, "ZotexTitle" },
        }

        return {
          value = e,
          ordinal = e.search, -- citekey still searchable
          display = function()
            return line, hl
          end,
        }
      end,
    }),
    sorter = conf.generic_sorter(opts),
    previewer = previewer,
    attach_mappings = function(prompt_bufnr, map)
      -- Multi-select toggle with <Tab>
      map("i", "<Tab>", function()
        actions.toggle_selection(prompt_bufnr)
        actions.move_selection_next(prompt_bufnr)
      end)
      map("n", "<Tab>", function()
        actions.toggle_selection(prompt_bufnr)
        actions.move_selection_next(prompt_bufnr)
      end)

      local function accept()
        local picker = action_state.get_current_picker(prompt_bufnr)
        local multi = picker:get_multi_selection()

        if not multi or #multi == 0 then
          local one = action_state.get_selected_entry()
          if one then
            multi = { one }
          else
            actions.close(prompt_bufnr)
            return
          end
        end

        actions.close(prompt_bufnr)

        local keys = {}

        for _, entry in ipairs(multi) do
          local e = entry.value
          if e and e.key then
            local added, write_err = ensure_in_project_bib(project_bib, e)
            if write_err then
              return
            end

            if added then
              info(("added %s → %s"):format(e.key, project_bib))
            else
              info(("using existing %s in %s"):format(e.key, project_bib))
            end

            table.insert(keys, e.key)
          end
        end

        -- Sort keys (your request)
        table.sort(keys)

        -- Insert single \cite{key1,key2,...}
        insert_citation(table.concat(keys, ","), template)
      end

      map("i", "<CR>", accept)
      map("n", "<CR>", accept)
      return true
    end,
  }):find()
end

function M.info(opts)
  opts = opts or {}
  local exported = opts.bib_path or vim.g.zotex_bib_path
  local project =
    opts.project_bib
    or vim.g.zotex_project_bib
    or detect_project_bib_from_tex()
    or buffer_project_bib()

  local buf = vim.api.nvim_get_current_buf()
  local bufname = vim.api.nvim_buf_get_name(buf)
  local cwd = vim.fn.getcwd()
  local dir = buffer_dir() or "(unknown)"

  local exported_ok = (exported and vim.fn.filereadable(exported) == 1) and "OK" or "MISSING"
  local project_ok = (project and vim.fn.filereadable(project) == 1) and "OK" or "MISSING"

  local lines = {
    "ZotexInfo",
    "---------",
    ("Buffer:   %s"):format(bufname ~= "" and bufname or "(no name / unsaved)"),
    ("Buf dir:  %s"):format(dir),
    ("CWD:      %s"):format(cwd),
    "",
    ("Exported bib: %s [%s]"):format(exported or "(unset)", exported_ok),
    ("Project bib:  %s [%s]"):format(project or "(unset)", project_ok),
    "",
    "Detected from TeX:",
    ("  %s"):format(detect_project_bib_from_tex() or "(none found)"),
    "",
    "Messages:",
    "  Zotex status/output appears in :messages",
    "",
    "Config vars:",
    ("  g:zotex_bib_path     = %s"):format(vim.g.zotex_bib_path or "(nil)"),
    ("  g:zotex_project_bib  = %s"):format(vim.g.zotex_project_bib or "(nil)"),
    ("  g:zotex_template     = %s"):format(vim.g.zotex_template or "(nil)"),
  }

  vim.cmd("botright new")
  vim.bo.buftype = "nofile"
  vim.bo.bufhidden = "wipe"
  vim.bo.swapfile = false
  vim.bo.modifiable = true
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.bo.modifiable = false
  vim.bo.filetype = "text"
  vim.api.nvim_buf_set_name(0, "ZotexInfo")
end

return M
