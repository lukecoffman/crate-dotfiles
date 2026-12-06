-- Everything the graph keys do. Prompts use native Neovim primitives:
-- confirm() for one-keystroke choices, vim.ui.input / vim.ui.select (Telescope
-- when present) for text and lists. Every change goes through the `atom` CLI.

local G = require("atomic.graph")
local backend = require("atomic.backend")

local M = {}

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "atomic" })
end

-- One-keystroke choice. items: { {label = "&theorem", value = "T"}, ... }
local function choose(msg, items, default)
  local labels = vim.tbl_map(function(it)
    return it.label
  end, items)
  local ok, n = pcall(vim.fn.confirm, msg, table.concat(labels, "\n"), default or 0)
  vim.cmd("redraw")
  if not ok or n == 0 then
    return nil
  end
  return items[n].value
end

M.TYPES = {
  { label = "&prose", value = "P" },
  { label = "&idea", value = "I" },
  { label = "&definition", value = "D" },
  { label = "&theorem", value = "T" },
  { label = "&lemma", value = "L" },
  { label = "pro&of", value = "PF" },
  { label = "&claim", value = "C" },
  { label = "&example", value = "E" },
  { label = "&question", value = "Q" },
  { label = "calc(&x)", value = "X" },
  { label = "&note", value = "N" },
}

M.RELATIONS = {
  { label = "&uses", value = "uses" },
  { label = "&supports", value = "supports" },
  { label = "&motivates", value = "motivates" },
  { label = "&elaborates", value = "elaborates" },
  { label = "&contradicts", value = "contradicts" },
  { label = "&alternative_to", value = "alternative_to" },
  { label = "&related", value = "related" },
  { label = "&flip direction", value = "~flip" },
}

M.STATUSES = { "checked", "tentative", "open", "draft", "scratch" }

local function refresh(S)
  vim.cmd("silent! checktime")
  G.fetch(S)
end

-- ------------------------------------------------------------------ creation

-- Put the cursor on the first empty line inside the template environment.
local function place_in_body(line)
  local last = vim.api.nvim_buf_line_count(0)
  for l = line or 1, last do
    local text = vim.fn.getline(l)
    if text:match("^\\begin{") and l < last and vim.fn.getline(l + 1) == "" then
      vim.api.nvim_win_set_cursor(0, { l + 1, 0 })
      return
    end
  end
  vim.api.nvim_win_set_cursor(0, { last, 0 })
end

-- n: new atom grown from the selected one (linked `related`; in view mode it is
-- inserted after the selection in the active view instead). N: standalone.
function M.new(S, standalone)
  local sel = S.selected
  local in_view = S.mode == "view" and S.view ~= nil and sel ~= nil
  local where = ""
  if not standalone and sel then
    where = in_view and (" (after " .. sel .. " in " .. (S.view == G.MARKED and "marked" or S.view) .. ")")
      or (" (related to " .. sel .. ")")
  end
  local t = choose("New atom" .. where .. ":", M.TYPES)
  if not t then
    return
  end
  vim.ui.input({ prompt = "Title (optional): " }, function(title)
    if title == nil then
      return
    end
    local args = { "new", t }
    if vim.trim(title) ~= "" then
      table.insert(args, vim.trim(title))
    end
    if not standalone and sel then
      if in_view and S.view ~= G.MARKED then
        vim.list_extend(args, { "--view", S.view, "--after", sel })
      elseif not in_view then
        vim.list_extend(args, { "--link", sel, "--rel", "related" })
      end
    end
    backend.act(S.root, args, function(data)
      if not standalone and in_view and S.view == G.MARKED then
        local k = (vim.fn.index(S.marked, sel) + 1)
        table.insert(S.marked, k + 1, data.id)
      end
      S.want = data.id
      if standalone or not sel then
        S.center = data.id -- a disconnected idea: its own little graph
        S.want = nil
        S.selected = data.id
      end
      G.edit(S, data.id)
      place_in_body(data.line)
      if G.config.insert_on_new then
        vim.cmd("startinsert")
      end
      G.fetch(S) -- the graph is up to date when we come back
    end, { quiet = true })
  end)
end

-- ------------------------------------------------------------- atom pickers

-- Pick an atom (Telescope with file preview if available). items come from
-- `atom list --json --bodies`; first: marked, then visible, then the rest.
function M.pick_atom(S, prompt, cb, opts)
  opts = opts or {}
  local args = { "list", "--bodies" }
  if S.show_archived or opts.archived then
    table.insert(args, "--all")
  end
  backend.json(S.root, args, function(ok, data)
    if not ok then
      return notify(data.error, vim.log.levels.ERROR)
    end
    local rank, refs = {}, {}
    for _, r in ipairs(opts.prefer or {}) do
      rank[r] = 0
      refs[r] = true
    end
    for i, id in ipairs(S.marked) do
      rank[id] = rank[id] or i
    end
    for id in pairs(S.data and S.data.nodes or {}) do
      rank[id] = rank[id] or 1000
    end
    local atoms = vim.tbl_filter(function(a)
      return a.id ~= opts.exclude
    end, data.atoms)
    table.sort(atoms, function(a, b)
      local ra, rb = rank[a.id] or 1e6, rank[b.id] or 1e6
      if ra ~= rb then
        return ra < rb
      end
      return a.mtime > b.mtime
    end)
    local function display(a)
      local tag = refs[a.id] and "refers " or rank[a.id] and (rank[a.id] < 1000 and "marked " or "here   ") or "       "
      return ("%-6s %s %-11s %-9s %s"):format(a.id, tag, a.type, a.status, a.title)
    end
    local has_telescope, pickers = pcall(require, "telescope.pickers")
    if not has_telescope then
      vim.ui.select(atoms, { prompt = prompt, format_item = display }, function(a)
        if a then
          cb(a.id)
        end
      end)
      return
    end
    local finders = require("telescope.finders")
    local conf = require("telescope.config").values
    local actions = require("telescope.actions")
    local state = require("telescope.actions.state")
    pickers
      .new({}, {
        prompt_title = prompt,
        finder = finders.new_table({
          results = atoms,
          entry_maker = function(a)
            local body = (a.body or ""):gsub("%s+", " ")
            return {
              value = a,
              display = display(a),
              ordinal = table.concat({ a.id, a.type, a.status, a.title, table.concat(a.views or {}, " "), body }, " "),
              path = S.root .. "/" .. a.file,
              filename = S.root .. "/" .. a.file,
            }
          end,
        }),
        sorter = conf.generic_sorter({}),
        previewer = conf.file_previewer({}),
        attach_mappings = function(bufnr)
          actions.select_default:replace(function()
            local entry = state.get_selected_entry()
            actions.close(bufnr)
            if entry then
              vim.schedule(function()
                cb(entry.value.id)
              end)
            end
          end)
          return true
        end,
      })
      :find()
  end)
end

-- /: search everything, then recenter the graph there (Enter then edits it).
function M.search(S)
  M.pick_atom(S, "Atoms: jump to (recenters the graph)", function(id)
    G.recenter(S, id)
  end, { archived = S.show_archived })
end

-- --------------------------------------------------------------------- edges

local function ask_relation(src, dst, cb)
  local rel = choose(("%s  ──?──▶  %s   (read: \"%s REL %s\")"):format(src, dst, src, dst), M.RELATIONS)
  if rel == "~flip" then
    return ask_relation(dst, src, cb)
  end
  if rel then
    cb(src, rel, dst)
  end
end

function M.link(S)
  local src = S.selected
  if not src then
    return
  end
  local prefer = {}
  for _, r in ipairs((S.data and S.data.nodes[src] or {}).refs or {}) do
    if r[2]:match("^%u+%d+$") then
      prefer[#prefer + 1] = r[2]
    end
  end
  M.pick_atom(S, "Link " .. src .. " to…", function(dst)
    ask_relation(src, dst, function(a, rel, b)
      backend.act(S.root, { "link", a, b, "--rel", rel }, function()
        refresh(S)
      end)
    end)
  end, { exclude = src, prefer = prefer })
end

function M.unlink(S)
  local id = S.selected
  local n = id and S.data and S.data.nodes[id]
  if not n then
    return
  end
  local items = {}
  for _, e in ipairs(n.out) do
    items[#items + 1] = { a = id, b = e[2], text = ("%s %s %s  %s"):format(id, e[1], e[2], G.title_of(S, e[2])) }
  end
  for _, e in ipairs(n["in"]) do
    items[#items + 1] = { a = e[2], b = id, text = ("%s %s %s  %s"):format(e[2], e[1], id, G.title_of(S, e[2])) }
  end
  if #items == 0 then
    return notify(id .. " has no edges")
  end
  vim.ui.select(items, { prompt = "Remove edge", format_item = function(it)
    return it.text
  end }, function(it)
    if it then
      backend.act(S.root, { "unlink", it.a, it.b }, function()
        refresh(S)
      end)
    end
  end)
end

-- ------------------------------------------------------------- atom metadata

function M.archive(S)
  local id = S.selected
  local n = id and S.data and S.data.nodes[id]
  if not n then
    return
  end
  local args = { "archive", id }
  if n.archived then
    table.insert(args, "--undo")
  end
  backend.act(S.root, args, function()
    refresh(S)
  end)
end

function M.set_status(S)
  local id = S.selected
  if not id then
    return
  end
  local items = vim.tbl_map(function(s)
    return { label = "&" .. s, value = s }
  end, M.STATUSES)
  local st = choose("Status of " .. id .. ":", items)
  if st then
    backend.act(S.root, { "set", id, "status", st }, function()
      refresh(S)
    end)
  end
end

function M.retitle(S)
  local id = S.selected
  if not id then
    return
  end
  vim.ui.input({ prompt = "Title of " .. id .. ": ", default = G.title_of(S, id) }, function(title)
    if title and vim.trim(title) ~= "" then
      backend.act(S.root, { "set", id, "title", vim.trim(title) }, function()
        refresh(S)
      end)
    end
  end)
end

-- ------------------------------------------------------------- marks & order

function M.toggle_mark(S)
  local id = S.selected
  if not id then
    return
  end
  local k = vim.fn.index(S.marked, id)
  if k >= 0 then
    table.remove(S.marked, k + 1)
  else
    table.insert(S.marked, id)
  end
  M.marks_changed(S)
end

function M.clear_marks(S)
  S.marked = {}
  M.marks_changed(S)
end

function M.marks_changed(S)
  if S.view == G.MARKED then
    G.fetch(S)
  else
    G.draw(S)
  end
  G.save_soon(S)
  M.update_preview(S, "marked")
end

-- J / K: move the selected atom later / earlier in the active view.
function M.reorder(S, delta)
  local id = S.selected
  if not id then
    return
  end
  if S.view == G.MARKED or (not S.view and #S.marked > 0 and vim.tbl_contains(S.marked, id)) then
    local k = vim.fn.index(S.marked, id) + 1
    if k == 0 then
      return notify(id .. " is not marked")
    end
    local j = math.max(1, math.min(#S.marked, k + delta))
    table.remove(S.marked, k)
    table.insert(S.marked, j, id)
    M.marks_changed(S)
    if S.view ~= G.MARKED then
      notify(("marked order: %s"):format(table.concat(S.marked, " → ")))
    end
    return
  end
  if not S.view then
    return notify("no active view to reorder (V chooses one; m marks atoms for a temporary order)")
  end
  backend.act(S.root, { "view", "move", S.view, id, delta < 0 and "--up" or "--down" }, function()
    G.fetch(S)
    M.update_preview(S, "view:" .. S.view)
  end)
end

function M.view_add(S)
  local id = S.selected
  if not id then
    return
  end
  local function add(name)
    if name == G.MARKED then
      if not vim.tbl_contains(S.marked, id) then
        table.insert(S.marked, id)
      end
      return M.marks_changed(S)
    end
    backend.act(S.root, { "view", "add", name, id }, function()
      G.fetch(S)
      M.update_preview(S, "view:" .. name)
    end)
  end
  if S.view then
    return add(S.view)
  end
  M.pick_view(S, "Add " .. id .. " to view", add, { marked = false })
end

function M.view_remove(S)
  local id = S.selected
  if not id then
    return
  end
  if not S.view then
    return notify("no active view (V chooses one)")
  end
  if S.view == G.MARKED then
    return M.toggle_mark(S)
  end
  backend.act(S.root, { "view", "remove", S.view, id }, function()
    G.fetch(S)
    M.update_preview(S, "view:" .. S.view)
  end)
end

-- ----------------------------------------------------------------------- views

function M.pick_view(S, prompt, cb, opts)
  opts = opts or {}
  local items = {}
  if opts.none then
    items[#items + 1] = { name = nil, text = "(no active view)" }
  end
  if opts.marked ~= false then
    items[#items + 1] = { name = G.MARKED, text = ("[marked]  temporary order of the %d marked atoms"):format(#S.marked) }
  end
  for _, v in ipairs(S.data and S.data.views or {}) do
    items[#items + 1] = { name = v.name, text = ("%-24s %3d atoms  %s"):format(v.name, v.count, v.file and ("→ " .. v.file) or "") }
  end
  if opts.new then
    items[#items + 1] = { name = "+new", text = "+ new empty view…" }
  end
  vim.ui.select(items, { prompt = prompt, format_item = function(it)
    return it.text
  end }, function(it)
    if not it then
      return
    end
    if it.name == "+new" then
      return M.view_new(S, {}, cb)
    end
    cb(it.name)
  end)
end

function M.set_active_view(S, name)
  S.view = name
  if name and S.mode == "semantic" then
    S.mode = "view"
  elseif not name and S.mode == "view" then
    S.mode = "semantic"
  end
  G.fetch(S)
end

function M.choose_view(S)
  M.pick_view(S, "Active view", function(name)
    M.set_active_view(S, name)
  end, { none = true })
end

function M.view_new(S, ids, cb)
  vim.ui.input({ prompt = "New view name: " }, function(name)
    if not name or vim.trim(name) == "" then
      return
    end
    name = vim.trim(name):gsub("%s+", "-")
    local args = { "view", "create", name }
    vim.list_extend(args, ids)
    backend.act(S.root, args, function()
      if cb then
        cb(name)
      else
        M.set_active_view(S, name)
      end
    end)
  end)
end

function M.view_menu(S)
  local active = S.view
  local named = active and active ~= G.MARKED
  local items = {
    { text = "Choose the active view", fn = function() M.choose_view(S) end },
    { text = ("Save the %d marked atoms (in order) as a new view"):format(#S.marked), fn = function()
      if #S.marked == 0 then
        return notify("nothing marked (m marks the selected atom)")
      end
      M.view_new(S, vim.deepcopy(S.marked))
    end },
    { text = "Create an empty view", fn = function() M.view_new(S, {}) end },
  }
  if S.selected then
    table.insert(items, { text = "Add " .. S.selected .. " to a view…", fn = function()
      M.pick_view(S, "Add " .. S.selected .. " to", function(name)
        backend.act(S.root, { "view", "add", name, S.selected }, function() G.fetch(S) end)
      end, { marked = false, new = true })
    end })
  end
  if #S.marked > 0 then
    table.insert(items, { text = ("Append the %d marked atoms to a view…"):format(#S.marked), fn = function()
      M.pick_view(S, "Append marked to", function(name)
        local args = { "view", "add", name }
        vim.list_extend(args, S.marked)
        backend.act(S.root, args, function() G.fetch(S) end)
      end, { marked = false, new = true })
    end })
  end
  if active then
    table.insert(items, { text = "Mark every atom of the active view (in view order)", fn = function()
      for _, id in ipairs(S.data.sequence or {}) do
        if not vim.tbl_contains(S.marked, id) then
          table.insert(S.marked, id)
        end
      end
      M.marks_changed(S)
    end })
  end
  table.insert(items, { text = "Mark the visible neighborhood (upstream first)", fn = function()
    for _, row in ipairs(S.data and S.data.rows or {}) do
      for _, id in ipairs(row) do
        if not vim.tbl_contains(S.marked, id) then
          table.insert(S.marked, id)
        end
      end
    end
    M.marks_changed(S)
  end })
  if named then
    vim.list_extend(items, {
      { text = "Rename view " .. active, fn = function()
        vim.ui.input({ prompt = "Rename " .. active .. " to: ", default = active }, function(new)
          if new and vim.trim(new) ~= "" and new ~= active then
            backend.act(S.root, { "view", "rename", active, vim.trim(new) }, function()
              M.set_active_view(S, vim.trim(new))
            end)
          end
        end)
      end },
      { text = "Set the .tex file " .. active .. " materializes into", fn = function()
        local cur
        for _, v in ipairs(S.data.views) do
          if v.name == active then
            cur = v.file
          end
        end
        vim.ui.input({ prompt = "Target file (empty: none): ", default = cur or (active .. ".tex") }, function(file)
          if file == nil then
            return
          end
          local args = { "view", "file", active }
          if vim.trim(file) ~= "" then
            table.insert(args, vim.trim(file))
          end
          backend.act(S.root, args, function() G.fetch(S) end)
        end)
      end },
      { text = "Materialize " .. active .. " into its .tex file", fn = function() M.materialize(S, active) end },
      { text = "Delete view " .. active .. " (atoms are kept)", fn = function()
        if vim.fn.confirm("Delete view " .. active .. "? Its atoms are not touched.", "&Yes\n&No", 2) == 1 then
          backend.act(S.root, { "view", "delete", active }, function() M.set_active_view(S, nil) end)
        end
      end },
    })
  end
  vim.list_extend(items, {
    { text = "Materialize all views that have a file", fn = function() M.materialize(S) end },
    { text = "Sync status (collaborator edits, conflicts, untracked prose)", fn = function() M.status(S.root) end },
  })
  vim.ui.select(items, { prompt = "Views" .. (active and (" — active: " .. (active == G.MARKED and "marked" or active)) or ""),
    format_item = function(it) return it.text end }, function(it)
    if it then
      it.fn()
    end
  end)
end

-- Run a sync-type command. Success: one line. Anything that needs attention
-- (conflicts, refusals, errors): the full report in the status window.
function M.run_report(root, args, always_window)
  backend.json(root, args, function(ok, data)
    local msgs = data.error and { data.error } or vim.deepcopy(data.messages or {})
    for _, d in ipairs(data.diagnostics or {}) do
      msgs[#msgs + 1] = d.level .. ": " .. d.message
    end
    vim.cmd("silent! checktime")
    local S = G.projects[root]
    if S and S.data then
      G.fetch(S)
    end
    if ok and not always_window then
      notify(backend.oneline({ "atom " .. args[1] .. ": " .. (#msgs > 0 and table.concat(msgs, "; ") or "ok") }))
    else
      if not ok then
        notify("atom " .. args[1] .. " needs attention (see the status window)", vim.log.levels.WARN)
      end
      M.status(root, { title = "atom " .. table.concat(args, " "), lines = msgs })
    end
  end)
end

function M.materialize(S, name)
  local args = { "materialize" }
  if name then
    table.insert(args, name)
  end
  M.run_report(S.root, args)
end

function M.merge(S)
  if #S.marked < 2 then
    return notify("mark at least two atoms to merge (m)")
  end
  local c = vim.fn.confirm(("Merge %s (in this order) into a new atom?\nThe originals are archived, not deleted."):format(table.concat(S.marked, ", ")),
    "&New atom\n&Into " .. S.marked[1] .. "\n&Cancel", 3)
  if c ~= 1 and c ~= 2 then
    return
  end
  local args = { "merge" }
  vim.list_extend(args, S.marked)
  if c == 2 then
    vim.list_extend(args, { "--into", S.marked[1] })
  end
  backend.act(S.root, args, function(data)
    S.marked = {}
    G.recenter(S, data.id)
  end)
end

-- -------------------------------------------------------------------- preview

M.jobs = {} -- root .. name -> { job, args }

local function job_alive(j)
  return j and vim.fn.jobwait({ j.job }, 0)[1] == -1
end

-- Every preview goes to ONE wrapper, build/preview/preview.tex, watched by one
-- latexmk. Sioyek's --new-window reuses the window already showing that PDF, so
-- switching between atom / marked / neighborhood / view re-renders a single
-- preview window (and never touches the window with your paper).
local PREVIEW = "preview"

-- What to preview, pinned at the moment you ask (the atom, the view name).
local function preview_target(S, scope)
  if scope == "view" and S.view == G.MARKED then
    scope = "marked"
  end
  if scope == "atom" then
    return S.selected and { scope = "atom", id = S.selected }
  elseif scope == "marked" then
    return { scope = "marked" }
  elseif scope == "neighborhood" then
    return S.center and { scope = "neighborhood", id = S.center, depth = S.depth }
  elseif scope == "view" then
    return S.view and { scope = "view", view = S.view }
  end
end

local function preview_args(S, t)
  local args
  if t.scope == "atom" then
    args = { "preview", t.id }
  elseif t.scope == "marked" then
    if #S.marked == 0 then
      return nil, "nothing marked (m marks atoms; their marking order is the preview order)"
    end
    args = { "preview", "--ids", table.concat(S.marked, ",") }
  elseif t.scope == "neighborhood" then
    args = { "preview", "--neighborhood", t.id, "--depth", tostring(t.depth) }
  elseif t.scope == "view" then
    args = { "preview", "--view", t.view }
  end
  vim.list_extend(args, { "--name", PREVIEW })
  return args
end

local function describe(t)
  return t.scope == "atom" and ("atom " .. t.id) or t.scope == "view" and ("view " .. t.view)
    or t.scope == "neighborhood" and ("neighborhood of " .. t.id) or "marked atoms"
end

-- Start the live preview, or (when latexmk is already watching) just rewrite
-- the wrapper with the new scope/order.
function M.preview(S, scope)
  local t = preview_target(S, scope)
  if not t then
    return notify(scope == "view" and "no active view (V chooses one)" or "nothing to preview", vim.log.levels.WARN)
  end
  local args, err = preview_args(S, t)
  if not args then
    return notify(err, vim.log.levels.WARN)
  end
  S.preview = t
  local key = S.root .. "::" .. PREVIEW
  if job_alive(M.jobs[key]) then
    local a = vim.deepcopy(args)
    table.insert(a, "--write-only")
    backend.json(S.root, a, function(ok, data)
      if ok then
        notify(backend.oneline({ "preview: " .. describe(t) .. " — " .. table.concat(data.ids, " → ") }))
      else
        notify(data.error, vim.log.levels.ERROR)
      end
    end)
    return
  end
  local errors = {}
  local function on_output(_, lines)
    for _, l in ipairs(lines) do
      if l:match("^!") or l:match("^%S+%.tex:%d+:") then
        errors[#errors + 1] = l
      elseif l:match("^preview order:") then
        notify(backend.oneline({ "preview: " .. describe(t) .. " — " .. l:gsub("^preview order: ", "") }))
      elseif l:match("Latexmk: All targets") or l:match("Output written on") then
        if #errors > 0 then
          notify(backend.oneline({ ("LaTeX errors in the preview (%d): %s"):format(#errors, errors[1]) }), vim.log.levels.WARN)
        end
        errors = {}
      elseif l:match("^error:") then
        notify(l, vim.log.levels.ERROR)
      end
    end
  end
  local cmdargs = vim.deepcopy(args)
  if not G.config.viewer then
    table.insert(cmdargs, "--no-viewer")
  end
  local job = vim.fn.jobstart(backend.command(cmdargs), {
    cwd = S.root,
    on_stdout = on_output,
    on_stderr = on_output,
    on_exit = function(_, code)
      if code ~= 0 and code ~= 143 and code ~= 129 then
        vim.schedule(function()
          notify("preview stopped (exit " .. code .. ")" .. (#errors > 0 and (": " .. errors[1]) or ""), vim.log.levels.WARN)
        end)
      end
    end,
  })
  M.jobs[key] = { job = job }
  notify("preview: compiling with latexmk -pvc" .. (G.config.viewer and " (Sioyek opens when ready)" or ""))
end

-- After the marks or a view's order change, re-render the preview if it shows them.
-- kind: "marked" or "view:NAME".
function M.update_preview(S, kind)
  local t = S.preview
  if not (t and job_alive(M.jobs[S.root .. "::" .. PREVIEW])) then
    return
  end
  if (kind == "marked" and t.scope == "marked") or (t.scope == "view" and kind == "view:" .. t.view) then
    local args = preview_args(S, t)
    if args then
      table.insert(args, "--write-only")
      backend.json(S.root, args, function() end)
    end
  end
end

function M.preview_menu(S)
  local items = {
    { label = "&atom " .. (S.selected or "-"), value = "atom" },
    { label = ("&marked (%d)"):format(#S.marked), value = "marked" },
    { label = "&neighborhood of " .. (S.center or "-") .. " (depth " .. S.depth .. ")", value = "neighborhood" },
    { label = "&view " .. (S.view == G.MARKED and "[marked]" or S.view or "(none)"), value = "view" },
  }
  local scope = choose("Preview:", items)
  if scope then
    M.preview(S, scope)
  end
end

function M.stop_previews()
  local n = 0
  for key, j in pairs(M.jobs) do
    if job_alive(j) then
      vim.fn.jobstop(j.job)
      n = n + 1
    end
    M.jobs[key] = nil
  end
  notify(n > 0 and ("stopped " .. n .. " preview(s)") or "no previews running")
end

-- --------------------------------------------------------------------- status

-- The status window: `atom status`, optionally below the report of the last action.
function M.status(root, report)
  local buf = vim.fn.bufnr("atomic://status")
  if buf == -1 then
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, "atomic://status")
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
  end
  local function fill()
    backend.text(root, { "status" }, function(_, text)
      local lines = {}
      if report then
        lines[#lines + 1] = "── " .. report.title .. " " .. string.rep("─", 60)
        for _, m in ipairs(report.lines) do
          vim.list_extend(lines, vim.split(m, "\n"))
        end
        vim.list_extend(lines, { "", "── atom status " .. string.rep("─", 60) })
      end
      vim.list_extend(lines, vim.split(text, "\n"))
      vim.list_extend(lines, { "", "S sync collaborator edits   M materialize all   a adopt untracked prose under cursor   r refresh   q close" })
      vim.bo[buf].modifiable = true
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].modifiable = false
    end)
  end
  local function run(args)
    M.run_report(root, args, true)
  end
  local map = function(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true })
  end
  map("q", "<cmd>close<cr>")
  map("r", function()
    report = nil
    fill()
  end)
  map("S", function() run({ "sync" }) end)
  map("M", function() run({ "materialize" }) end)
  map("a", function()
    local file, start = vim.fn.getline("."):match("^%s*(%S+%.tex):(%d+)%-%d+")
    if not file then
      return notify("put the cursor on an UNTRACKED line (file:start-end)")
    end
    local t = choose("Adopt " .. file .. ":" .. start .. " as:", M.TYPES, 1)
    if t then
      run({ "adopt", file, "--line", start, "--type", t })
    end
  end)
  local win = vim.fn.bufwinid(buf)
  if win == -1 then
    vim.cmd("botright 16split")
    vim.api.nvim_win_set_buf(0, buf)
  else
    vim.api.nvim_set_current_win(win)
  end
  fill()
end

-- ---------------------------------------------------------------------- split

-- :AtomSplit on a visual range of an atom buffer.
function M.split(line1, line2)
  local buf = vim.api.nvim_get_current_buf()
  local root = backend.root(vim.fs.dirname(vim.api.nvim_buf_get_name(buf)))
  local id = root and G.atom_id_of(buf, root)
  if not id then
    return notify("not an atom file", vim.log.levels.WARN)
  end
  if vim.bo[buf].modified then
    vim.cmd("silent write")
  end
  local how = choose(("Lines %d-%d of %s into a new atom:"):format(line1, line2, id), {
    { label = "&move them", value = "move" },
    { label = "&copy them", value = "copy" },
  })
  if not how then
    return
  end
  local t = choose("Type of the new atom:", M.TYPES)
  if not t then
    return
  end
  local args = { "split", id, "--lines", line1 .. "-" .. line2, "--type", t }
  if how == "copy" then
    table.insert(args, "--copy")
  end
  backend.act(root, args, function(data)
    vim.cmd("silent! checktime")
    local S = G.get(root)
    S.want = data.id
    if S.data then
      G.fetch(S)
    end
  end)
end

-- ---------------------------------------------------------------------- keys

-- ⏎ on a "+N more" group: pick one of the atoms that did not fit, recenter there.
function M.pick_hidden(S)
  local hidden = S.layout and S.layout.more and S.layout.more[S.selected]
  if not hidden then
    return
  end
  vim.ui.select(hidden, { prompt = "Atoms that did not fit", format_item = function(id)
    return id .. "  " .. G.title_of(S, id)
  end }, function(id)
    if id then
      G.recenter(S, id)
    end
  end)
end

-- i / o: the inbox and the overview are temporary modes; pressing the key
-- again (or g on an atom) returns to the mode you came from.
function M.toggle_mode(S, mode)
  if S.mode == mode then
    S.mode = S.prev_mode or "semantic"
  else
    if S.mode ~= "inbox" and S.mode ~= "components" then
      S.prev_mode = S.mode
    end
    S.mode, S.inbox_pos = mode, 1
  end
  G.fetch(S)
end

function M.toggle_inbox(S)
  M.toggle_mode(S, "inbox")
end

function M.attach(S, buf)
  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, function()
      fn(S)
    end, { buffer = buf, nowait = true, silent = true, desc = "atomic: " .. desc })
  end
  -- Keys that act on one atom do nothing useful on a "+N more" group.
  local function amap(lhs, fn, desc)
    map(lhs, function()
      if G.atom(S) or not S.selected then
        return fn(S)
      end
      notify("that is a group of atoms that did not fit; ⏎ picks one")
    end, desc)
  end
  map("<CR>", function()
    if G.atom(S) then
      G.edit(S)
    else
      M.pick_hidden(S)
    end
  end, "edit atom")
  amap("<C-v>", function() G.edit(S, nil, "vsplit") end, "edit atom in a split")
  map("h", function() G.move(S, "h") end, "move left")
  map("j", function() G.move(S, "j") end, "move down")
  map("k", function() G.move(S, "k") end, "move up")
  map("l", function() G.move(S, "l") end, "move right")
  map("<Left>", function() G.move(S, "h") end, "move left")
  map("<Down>", function() G.move(S, "j") end, "move down")
  map("<Up>", function() G.move(S, "k") end, "move up")
  map("<Right>", function() G.move(S, "l") end, "move right")
  map("g", function()
    if G.atom(S) then
      G.recenter(S, S.selected)
    else
      M.pick_hidden(S)
    end
  end, "recenter on selected")
  map("c", function()
    local d = S.data or {}
    if S.mode == "components" then
      return G.select(S, (d.cards and d.cards[1] and d.cards[1].hub) or (d.islands and d.islands[1]))
    end
    local list = S.mode == "view" or S.mode == "inbox"
    G.select(S, list and d.rows and d.rows[1] and d.rows[1][1] or S.center)
  end, "select center (view mode, inbox: first)")
  map("[", function() S.depth = math.max(1, S.depth - 1); G.fetch(S) end, "depth -")
  map("]", function() S.depth = math.min(8, S.depth + 1); G.fetch(S) end, "depth +")
  map("<Tab>", function()
    local k = (vim.fn.index(G.MODES, S.mode) + 1) % #G.MODES + 1
    local mode = G.MODES[k]
    if mode == "view" and not S.view then
      if #S.marked > 0 then
        S.view = G.MARKED
      else
        mode = G.MODES[k % #G.MODES + 1]
      end
    end
    S.mode = mode
    G.fetch(S)
  end, "cycle mode")
  map("i", M.toggle_inbox, "inbox")
  map("o", function() M.toggle_mode(S, "components") end, "overview of all clusters")
  map("D", function()
    S.detail_inline = not S.detail_inline
    G.draw(S)
    G.save_soon(S)
  end, "detail pane: split / inline")
  map("b", G.back, "history back")
  map("<C-o>", G.back, "history back")
  map("f", G.forward, "history forward")
  map("<C-i>", G.forward, "history forward")
  map("/", M.search, "search")
  amap("n", function() M.new(S, false) end, "new atom grown from selected")
  map("N", function() M.new(S, true) end, "new standalone atom")
  amap("a", M.link, "link")
  amap("x", M.unlink, "unlink")
  amap("A", M.archive, "archive / unarchive")
  amap("t", M.set_status, "set status")
  amap("R", M.retitle, "retitle")
  -- No <Space> mapping here: <Space> is the leader, so <leader>g must still
  -- toggle back to the editor from the graph.
  amap("m", M.toggle_mark, "mark / unmark")
  map("U", M.clear_marks, "clear marks")
  amap("J", function() M.reorder(S, 1) end, "move later in view")
  amap("K", function() M.reorder(S, -1) end, "move earlier in view")
  amap("+", M.view_add, "add to active view")
  amap("-", M.view_remove, "remove from active view")
  map("V", M.choose_view, "choose active view")
  map("v", M.view_menu, "view menu")
  map("M", M.merge, "merge marked")
  map("p", M.preview_menu, "preview")
  map("P", function() M.stop_previews() end, "stop previews")
  map("s", function() M.status(S.root) end, "sync status")
  map("H", function() S.show_archived = not S.show_archived; G.fetch(S) end, "toggle archived")
  map("r", refresh, "refresh")
  map("?", function() S.show_help = not S.show_help; G.draw(S) end, "help")
  map("q", G.leave, "back to editor")
end

-- ------------------------------------------------------------------ labels

-- Insert \ref{…} (\eqref for eq: labels) at the cursor, picked from every
-- \label in the project. Works from insert mode (<C-g>r) and normal mode.
function M.insert_ref()
  local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
  local root = backend.root(vim.fs.dirname(vim.api.nvim_buf_get_name(buf)))
  if not root then
    return notify("not inside an atomic project", vim.log.levels.WARN)
  end
  local insert_mode = vim.api.nvim_get_mode().mode:sub(1, 1) == "i"
  local row, col = unpack(vim.api.nvim_win_get_cursor(win))
  if not insert_mode then
    local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
    col = math.min(col + 1, #line) -- like `a`: after the character under the cursor
  end
  local here = G.atom_id_of(buf, root)
  backend.json(root, { "labels" }, function(ok, data)
    if not ok then
      return notify(data.error, vim.log.levels.ERROR)
    end
    local items = vim.tbl_filter(function(l)
      return not l.archived
    end, data.labels)
    vim.ui.select(items, { prompt = "Insert reference", format_item = function(l)
      return ("%-30s %-6s %-5s %s"):format(l.label, l.atom or "", l.number and ("(" .. l.number .. ")") or "", l.title or "")
    end }, function(l)
      if not l or not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      local text = (l.label:match("^eq") and "\\eqref{" or "\\ref{") .. l.label .. "}"
      vim.api.nvim_set_current_win(win)
      vim.api.nvim_buf_set_text(buf, row - 1, col, row - 1, col, { text })
      local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
      vim.api.nvim_win_set_cursor(win, { row, col + #text })
      if insert_mode then
        vim.cmd(col + #text >= #line and "startinsert!" or "startinsert")
      end
      if l.atom and here and l.atom ~= here then
        notify(("%s → %s: shows as a suggested link in the graph (a confirms it)"):format(here, l.atom))
      end
    end)
  end)
end

return M
