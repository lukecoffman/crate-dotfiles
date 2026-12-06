-- The graph workspace: one scratch buffer per project showing the local graph
-- around a center atom, a detail pane for the selected atom, and the state
-- that makes graph -> edit -> return land in exactly the same place.

local render = require("atomic.render")
local backend = require("atomic.backend")

local M = {}

M.MARKED = "[marked]" -- pseudo-view: the marked atoms, in marking order
M.MODES = { "semantic", "combined", "view" }
M.projects = {} -- root -> state
M.ns = vim.api.nvim_create_namespace("atomic_graph")
M.config = { depth = 2, autosave = true, insert_on_new = true, viewer = true, detail_split = true }

local UI_STATE = ".atomic/ui-state.json"
local PERSIST = { "center", "selected", "depth", "mode", "prev_mode", "view", "marked", "show_archived", "history", "hidx", "detail_inline" }

-- --------------------------------------------------------------------- state

local function read_ui(root)
  local path = root .. "/" .. UI_STATE
  if vim.fn.filereadable(path) == 0 then
    return {}
  end
  local ok, data = pcall(vim.json.decode, table.concat(vim.fn.readfile(path), "\n"))
  return ok and type(data) == "table" and data or {}
end

function M.get(root)
  local S = M.projects[root]
  if S then
    return S
  end
  S = {
    root = root,
    depth = M.config.depth,
    mode = "semantic",
    marked = {},
    history = {},
    hidx = 0,
    show_archived = false,
    show_help = false,
    req = 0,
  }
  for k, v in pairs(read_ui(root)) do
    if vim.tbl_contains(PERSIST, k) and v ~= vim.NIL then
      S[k] = v
    end
  end
  if S.mode == "inbox" or S.mode == "components" then
    S.mode = S.prev_mode or "semantic" -- the inbox and overview are temporary; reopen in the graph
  end
  M.projects[root] = S
  return S
end

function M.save(S)
  local out = {}
  for _, k in ipairs(PERSIST) do
    out[k] = S[k]
  end
  local dir = S.root .. "/.atomic"
  vim.fn.mkdir(dir, "p")
  pcall(vim.fn.writefile, { vim.json.encode(out) }, S.root .. "/" .. UI_STATE)
end

local save_timer
function M.save_soon(S)
  if save_timer then
    save_timer:stop()
  end
  save_timer = vim.defer_fn(function()
    save_timer = nil
    M.save(S)
  end, 400)
end

function M.state_for_buf(buf)
  for _, S in pairs(M.projects) do
    if S.buf == buf then
      return S
    end
  end
end

function M.current()
  local S = M.state_for_buf(vim.api.nvim_get_current_buf())
  if S then
    return S
  end
  local root = backend.root(vim.api.nvim_buf_get_name(0))
  return root and M.get(root)
end

function M.atom_id_of(buf, root)
  local name = vim.api.nvim_buf_get_name(buf)
  local id = name:match("/atoms/([%u]+%d+)%.tex$")
  if id and root and vim.fs.normalize(name) == vim.fs.normalize(root .. "/atoms/" .. id .. ".tex") then
    return id
  end
  return id
end

function M.marked_index(S)
  local idx = {}
  for i, id in ipairs(S.marked) do
    idx[id] = i
  end
  return idx
end

function M.atom_path(S, id)
  return S.root .. "/atoms/" .. id .. ".tex"
end

function M.title_of(S, id)
  local d = S.data
  local n = d and ((d.nodes or {})[id] or (d.index or {})[id])
  return n and n.title or ""
end

-- ------------------------------------------------------------------- fetching

local function graph_args(S)
  local args = { "graph" }
  if S.center then
    table.insert(args, S.center)
  end
  vim.list_extend(args, { "--depth", tostring(S.depth), "--mode", S.mode })
  if S.view == M.MARKED then
    vim.list_extend(args, { "--seq", table.concat(S.marked, ",") })
  elseif S.view then
    vim.list_extend(args, { "--view", S.view })
  end
  if S.show_archived then
    table.insert(args, "--archived")
  end
  return args
end

-- Ask the backend for the current graph, then redraw. S.want (an atom id)
-- is selected if visible, else becomes the new center.
function M.fetch(S, cb, opts)
  opts = opts or {}
  S.req = S.req + 1
  local req = S.req
  backend.json(S.root, graph_args(S), function(ok, data)
    if req ~= S.req then
      return
    end
    if not ok then
      local err = data.error or "graph failed"
      if S.view and S.view ~= M.MARKED and err:match("no view") then
        vim.notify("view " .. S.view .. " no longer exists", vim.log.levels.WARN, { title = "atomic" })
        S.view = nil
        if S.mode == "view" then
          S.mode = "semantic"
        end
        return M.fetch(S, cb)
      end
      vim.notify(err, vim.log.levels.ERROR, { title = "atomic" })
      return
    end
    S.data = data
    S.center = data.center
    if S.want then
      local want = S.want
      S.want = nil
      if data.nodes[want] then
        S.selected = want
      elseif want ~= S.center then
        return M.recenter(S, want, { select = want })
      end
    end
    if S.mode == "inbox" and not data.nodes[S.selected or ""] then
      local row = data.rows[math.min(S.inbox_pos or 1, #data.rows)]
      S.selected = row and row[1] or S.selected
    end
    if S.mode == "components" and not data.nodes[S.selected or ""] then
      S.selected = (data.cards[1] and data.cards[1].hub) or data.islands[1] or S.selected
    end
    if not S.selected or not data.nodes[S.selected] then
      S.selected = data.center
      if S.mode == "view" and data.rows[1] then
        S.selected = S.selected and data.nodes[S.selected] and S.selected or data.rows[1][1]
      end
    end
    -- Marks of atoms that no longer exist are dropped.
    if data.index then
      local keep = {}
      for _, id in ipairs(S.marked) do
        if data.index[id] or data.nodes[id] then
          keep[#keep + 1] = id
        end
      end
      S.marked = keep
    end
    -- History: every change of center (search, recenter, capture, ...) is an entry.
    if S.hidx == 0 or not S.history[S.hidx] then
      S.history, S.hidx = { M.snapshot(S) }, 1
    elseif S.history[S.hidx].center ~= S.center and not opts.history_nav then
      for i = #S.history, S.hidx + 1, -1 do
        S.history[i] = nil
      end
      table.insert(S.history, M.snapshot(S))
      if #S.history > 100 then
        table.remove(S.history, 1)
      end
      S.hidx = #S.history
    else
      S.history[S.hidx] = M.snapshot(S)
    end
    M.draw(S)
    M.save_soon(S)
    if cb then
      cb()
    end
  end)
end

-- -------------------------------------------------------------------- history

function M.snapshot(S)
  return { center = S.center, selected = S.selected, mode = S.mode, view = S.view, depth = S.depth }
end

local function apply(S, snap)
  S.center, S.selected, S.mode, S.view, S.depth = snap.center, snap.selected, snap.mode, snap.view, snap.depth
end

function M.recenter(S, id, opts)
  opts = opts or {}
  if S.hidx > 0 then
    S.history[S.hidx] = M.snapshot(S)
  end
  S.center = id
  S.selected = opts.select or id
  if S.mode == "inbox" or S.mode == "components" then
    S.mode = S.prev_mode or "semantic"
  end
  if S.mode == "view" and not vim.tbl_contains(S.data and S.data.sequence or {}, id) then
    S.mode = "semantic" -- the atom is not in the active view: show its neighborhood
  end
  M.fetch(S)
end

function M.back(S)
  if S.hidx <= 1 then
    vim.notify("graph history: at the oldest entry", vim.log.levels.INFO, { title = "atomic" })
    return
  end
  S.history[S.hidx] = M.snapshot(S)
  S.hidx = S.hidx - 1
  apply(S, S.history[S.hidx])
  M.fetch(S, nil, { history_nav = true })
end

function M.forward(S)
  if S.hidx >= #S.history then
    vim.notify("graph history: at the newest entry", vim.log.levels.INFO, { title = "atomic" })
    return
  end
  S.history[S.hidx] = M.snapshot(S)
  S.hidx = S.hidx + 1
  apply(S, S.history[S.hidx])
  M.fetch(S, nil, { history_nav = true })
end

-- -------------------------------------------------------------------- drawing

local KEYS_SHORT = {
  { "↵", "edit" }, { "n", "new" }, { "a", "link" }, { "x", "unlink" }, { "m", "mark" }, { "/", "search" },
  { "g", "recenter" }, { "⇥", "mode" }, { "i", "inbox" }, { "o", "overview" }, { "v", "views" }, { "p", "preview" },
  { "?", "help" },
}

M.HELP = {
  "Graph                          Atoms                            Views & order",
  "  h j k l   move (spatial)       ↵     edit atom                  V     choose active view",
  "  g         recenter here        <C-v> edit in a split            +  -  add to / remove from view",
  "  c         jump to center       n     new atom linked here       J  K  move later / earlier in view",
  "  [  ]      depth − / +          N     new standalone atom        v     view menu (create, rename,",
  "  <Tab>     semantic/combined/   a     link to another atom              file, materialize, ...)",
  "            view mode            x     remove a link              m     mark / unmark (ordered)",
  "  b  f      history back/fwd     A     archive / unarchive        U     clear marks",
  "  /         search & recenter    t     set status                 M     merge marked atoms",
  "  H         show archived        R     rename (title)             i     inbox (unplaced, open)",
  "                                                                  o     overview of all clusters",
  "  r         refresh              p     preview menu               s     sync status",
  "  q, <leader>g  back to editor  P     stop previews              D     detail: split / inline",
  "                                                                  ?     close help",
}

local function add(lines, hls, text, hl)
  lines[#lines + 1] = text
  if hl then
    hls[#hls + 1] = { #lines - 1, 0, #text, hl }
  end
end

-- One line from {text, hl} pieces.
local function pieces(lines, hls, parts)
  local text = ""
  for _, p in ipairs(parts) do
    if p[2] and #p[1] > 0 then
      hls[#hls + 1] = { #lines, #text, #text + #p[1], p[2] }
    end
    text = text .. p[1]
  end
  lines[#lines + 1] = text
end

-- The same hints as a 'winbar' for the detail window, as many as fit.
local function footer_bar(width)
  local out, used = { "%#AtomChip# ◆ %#AtomDim# " }, 4
  for _, k in ipairs(KEYS_SHORT) do
    local w = vim.fn.strdisplaywidth(k[1] .. " " .. k[2] .. "   ")
    if used + w > width then
      break
    end
    out[#out + 1] = ("%%#AtomKey#%s%%#AtomDim# %s   "):format(k[1], k[2])
    used = used + w
  end
  return table.concat(out)
end

local function footer(lines, hls)
  local parts = { { " ", nil } }
  for i, k in ipairs(KEYS_SHORT) do
    parts[#parts + 1] = { k[1], "AtomKey" }
    parts[#parts + 1] = { " " .. k[2] .. (i < #KEYS_SHORT and "   " or ""), "AtomDim" }
  end
  pieces(lines, hls, parts)
end

-- Color every atom id in lines[from..] by its type.
local function color_ids(S, lines, hls, from)
  local index = S.data and S.data.index or {}
  for li = from, #lines do
    for s, id, e in lines[li]:gmatch("()%f[%w](%u+%d%d%d+)%f[%W]()") do
      local info = index[id]
      if info then
        hls[#hls + 1] = { li - 1, s - 1, e - 1, render.type_hl[info.type] or "AtomProse" }
      end
    end
  end
end

local function header(S, lines, hls)
  local d = S.data or {}
  local parts = { { " ◆ atomic ", "AtomPill" }, { "  ", nil } }
  local function seg(text, hl)
    if #parts > 2 then
      parts[#parts + 1] = { "  ·  ", "AtomRule" }
    end
    parts[#parts + 1] = { text, hl or "AtomDim" }
  end
  local label = S.mode == "inbox" and ("inbox " .. (d.inbox_count or 0))
    or S.mode == "components" and ("overview · " .. #(d.cards or {}) .. " clusters, " .. #(d.islands or {}) .. " islands")
    or S.mode
  seg(label, "AtomKey")
  if S.mode ~= "view" and S.mode ~= "inbox" and S.mode ~= "components" then
    seg("depth " .. S.depth)
    if S.center then
      seg(S.center, render.type_hl[((d.index or {})[S.center] or {}).type] or "AtomProse")
    end
  end
  if S.view == M.MARKED then
    seg("view marked (" .. #S.marked .. ")", "AtomEdgeOrder")
  elseif S.view then
    seg("view " .. S.view, "AtomEdgeOrder")
  end
  if #S.marked > 0 and S.view ~= M.MARKED then
    seg("marked " .. #S.marked, "AtomMarked")
  end
  if S.show_archived then
    seg("showing archived")
  end
  if S.mode ~= "inbox" and (d.inbox_count or 0) > 0 then
    seg("inbox " .. d.inbox_count, "AtomMore")
  end
  local stats = d.stats
  if stats then
    seg(("%d atoms · %d components"):format(stats.atoms - stats.archived, stats.components))
  end
  pieces(lines, hls, parts)
  add(lines, hls, "")
end

local function wrap_items(prefix, items, width)
  local out, line = {}, prefix
  for i, item in ipairs(items) do
    local sep = i == 1 and "" or " · "
    if vim.fn.strdisplaywidth(line .. sep .. item) > width and line ~= prefix then
      out[#out + 1] = line
      line = string.rep(" ", vim.fn.strdisplaywidth(prefix)) .. item
    else
      line = line .. sep .. item
    end
  end
  out[#out + 1] = line
  return out
end

local function detail(S, lines, hls, width, split)
  local d = S.data
  local id = S.selected
  local n = d and id and d.nodes[id]
  local rule = string.rep("─", math.min(width - 2, 100))
  if not split then
    add(lines, hls, "")
    add(lines, hls, rule, "AtomRule")
  end
  local first = #lines + 1
  local hidden = S.layout and S.layout.more and S.layout.more[id]
  if hidden then
    add(lines, hls, ("%d more atoms in this row did not fit the window  (⏎ picks one)"):format(#hidden), "AtomMore")
    local items = {}
    for _, h in ipairs(hidden) do
      items[#items + 1] = h .. " " .. render.truncate(M.title_of(S, h), 28)
    end
    for _, l in ipairs(wrap_items("  ", items, width - 2)) do
      add(lines, hls, l)
    end
    return
  end
  if not n then
    add(lines, hls, "")
    return
  end
  local title = n.title ~= "" and n.title or "(untitled)"
  local type_hl = render.type_hl[n.type] or "AtomProse"
  local status_hl = render.status_hl[n.status] or "AtomStatus"
  pieces(lines, hls, {
    { " ", "AtomChip" }, { render.glyph(n.status), status_hl .. "Chip" }, { " ", "AtomChip" },
    { id, type_hl .. "Chip" }, { " ", "AtomChip" }, { "  " .. title, "AtomDetailTitle" },
  })
  local vs = {}
  for _, v in ipairs(n.views) do
    vs[#vs + 1] = v[1] .. " #" .. v[2]
  end
  pieces(lines, hls, {
    { "  " .. n.type, type_hl }, { "  ·  ", "AtomRule" }, { n.status, status_hl }, { "  ·  ", "AtomRule" },
    { n.file, "AtomDim" }, { "  ·  ", "AtomRule" },
    { #vs > 0 and ("in " .. table.concat(vs, ", ")) or "in no view", #vs > 0 and "AtomEdgeOrder" or "AtomDim" },
  })
  add(lines, hls, "")
  -- Relations, grouped by phrase.
  local groups, order = {}, {}
  local function put(phrase, other)
    if not groups[phrase] then
      groups[phrase] = {}
      order[#order + 1] = phrase
    end
    local t = M.title_of(S, other)
    table.insert(groups[phrase], other .. (t ~= "" and (" " .. render.truncate(t, 28)) or ""))
  end
  for _, e in ipairs(n.out) do
    put(e[1]:gsub("_", " "), e[2])
  end
  for _, e in ipairs(n["in"]) do
    local rel = (d.relations or {})[e[1]]
    put(rel and rel.inverse or (e[1] .. " (from)"), e[2])
  end
  if #order == 0 then
    add(lines, hls, "  no relations yet  ·  a links it, n grows from it", "AtomDim")
  end
  for _, phrase in ipairs(order) do
    for _, l in ipairs(wrap_items(("  %-14s "):format(phrase), groups[phrase], width - 2)) do
      add(lines, hls, l)
      hls[#hls + 1] = { #lines - 1, 0, math.min(#l, 17), "AtomKey" }
    end
  end
  -- \ref and \cite found in the body.
  local linked = {}
  for _, e in ipairs(n.out) do
    linked[e[2]] = true
  end
  for _, e in ipairs(n["in"]) do
    linked[e[2]] = true
  end
  local refs, warn_refs = {}, false
  for _, r in ipairs(n.refs or {}) do
    local label, where = r[1], r[2]
    if where == "undefined" then
      refs[#refs + 1] = "! " .. label .. " (undefined)"
      warn_refs = true
    elseif where == "paper" then
      refs[#refs + 1] = label .. " (paper)"
    elseif where == "file" then
      refs[#refs + 1] = label .. " (.tex file)"
    elseif where ~= "" then
      refs[#refs + 1] = where .. " " .. label .. (linked[where] and "" or " ┆ suggested, a links")
    end
  end
  if #refs > 0 then
    for _, l in ipairs(wrap_items(("  %-14s "):format("refers to"), refs, width - 2)) do
      add(lines, hls, l, warn_refs and "DiagnosticWarn" or nil)
      hls[#hls + 1] = { #lines - 1, 0, math.min(#l, 17), "AtomKey" }
    end
  end
  local cites, warn_cites = {}, false
  for _, c in ipairs(n.cites or {}) do
    cites[#cites + 1] = c[2] and c[1] or ("! " .. c[1] .. " (not in .bib)")
    warn_cites = warn_cites or not c[2]
  end
  if #cites > 0 then
    for _, l in ipairs(wrap_items(("  %-14s "):format("cites"), cites, width - 2)) do
      add(lines, hls, l, warn_cites and "DiagnosticWarn" or nil)
      hls[#hls + 1] = { #lines - 1, 0, math.min(#l, 17), "AtomKey" }
    end
  end
  if #(n.reasons or {}) > 0 then
    add(lines, hls, ("  %-14s %s  ·  a links it, t settles its status, A archives"):format("inbox", table.concat(n.reasons, ", ")), "AtomMore")
  end
  local seq = d.sequence or {}
  local k = vim.fn.index(seq, id) + 1
  if S.view and k > 0 then
    local name = S.view == M.MARKED and "marked order" or S.view
    local prev = seq[k - 1] and ("after " .. seq[k - 1]) or "first"
    local nxt = seq[k + 1] and ("before " .. seq[k + 1]) or "last"
    add(lines, hls, ("  %-14s #%d of %d · %s · %s   (J/K move)"):format(name, k, #seq, prev, nxt), "AtomEdgeOrder")
  end
  if #(n.excerpt or {}) > 0 then
    add(lines, hls, "")
  end
  for _, l in ipairs(n.excerpt or {}) do
    pieces(lines, hls, { { "  ▎ ", "AtomRule" }, { l, "AtomExcerpt" } })
  end
  if #S.marked > 0 then
    add(lines, hls, "")
    for _, l in ipairs(wrap_items("marked  ", vim.tbl_map(function(m)
      return m
    end, S.marked), width - 2)) do
      add(lines, hls, (l:gsub(" · ", " → ")), "AtomMarked")
    end
  end
  color_ids(S, lines, hls, first + 2)
  if not split then
    add(lines, hls, rule, "AtomRule")
  end
end

local function win_of(S)
  local cur = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(cur) == S.buf then
    return cur
  end
  local w = vim.fn.bufwinid(S.buf)
  return w ~= -1 and w or nil
end

function M.draw(S)
  if not (S.buf and vim.api.nvim_buf_is_valid(S.buf)) then
    return
  end
  local win = win_of(S)
  local width = win and vim.api.nvim_win_get_width(win) or 100
  local lines, hls = {}, {}
  header(S, lines, hls)
  if S.show_help then
    for _, l in ipairs(M.HELP) do
      add(lines, hls, l, "AtomHelp")
    end
    add(lines, hls, "")
  end
  local d = S.data
  S.layout, S.offset = nil, nil
  if not d then
    add(lines, hls, "  loading…", "AtomDim")
  elseif d.mode == "components" then
    if #(d.cards or {}) + #(d.islands or {}) == 0 then
      add(lines, hls, "  No atoms yet. Press N to capture the first idea.", "AtomDim")
    else
      local g = render.cards(d, { width = width, marked = M.marked_index(S) })
      S.layout, S.offset = g, #lines
      for _, l in ipairs(g.lines) do
        lines[#lines + 1] = l
      end
      for _, h in ipairs(g.hls) do
        hls[#hls + 1] = { h[1] + S.offset, h[2], h[3], h[4] }
      end
    end
  elseif #d.rows == 0 then
    if S.mode == "inbox" then
      add(lines, hls, "  Inbox empty: every atom is linked and settled.  (i goes back)", "AtomDim")
    elseif S.mode == "view" then
      add(lines, hls, "  No active view (or it is empty).", "AtomDim")
      add(lines, hls, "  V chooses a view; m marks atoms to build a temporary one; <Tab> switches mode.", "AtomDim")
    else
      add(lines, hls, "  No atoms yet. Press n to capture the first idea.", "AtomDim")
    end
  elseif d.mode == "inbox" then
    local g = render.list(d, { width = width })
    S.layout, S.offset = g, #lines
    for _, l in ipairs(g.lines) do
      lines[#lines + 1] = l
    end
    for _, h in ipairs(g.hls) do
      hls[#hls + 1] = { h[1] + S.offset, h[2], h[3], h[4] }
    end
  else
    local g = render.graph(d, {
      width = width,
      marked = (d.mode == "view" and S.view == M.MARKED) and {} or M.marked_index(S),
      sequence_index = d.mode == "view",
      title_max = d.mode == "view" and 60 or 28,
    })
    S.layout, S.offset = g, #lines
    for _, l in ipairs(g.lines) do
      lines[#lines + 1] = l
    end
    for _, h in ipairs(g.hls) do
      hls[#hls + 1] = { h[1] + S.offset, h[2], h[3], h[4] }
    end
    local notes = {}
    if d.truncated and d.truncated > 0 then
      notes[#notes + 1] = d.truncated .. " more atoms within depth not shown"
    end
    if g.undrawn > 0 then
      notes[#notes + 1] = g.undrawn .. (g.undrawn == 1 and " edge" or " edges") .. " between distant rows not drawn (listed in the detail)"
    end
    if #notes > 0 then
      add(lines, hls, "")
      add(lines, hls, "  " .. table.concat(notes, "  ·  "), "AtomRule")
    end
  end
  -- The detail pane: its own split under the graph (always visible, however
  -- tall the graph), or inline below it (D toggles).
  local dwin = (win and not S.detail_inline) and M.ensure_detail(S, win) or nil
  local dlines, dhls = lines, hls
  if dwin then
    dlines, dhls = {}, {}
  else
    M.close_detail(S)
  end
  detail(S, dlines, dhls, width, dwin ~= nil)
  if not dwin then
    footer(dlines, dhls)
  end
  if dwin then
    M.fill_detail(S, dwin, win, dlines, dhls)
  end

  vim.bo[S.buf].modifiable = true
  vim.api.nvim_buf_set_lines(S.buf, 0, -1, false, lines)
  vim.bo[S.buf].modifiable = false
  vim.bo[S.buf].modified = false
  vim.api.nvim_buf_clear_namespace(S.buf, M.ns, 0, -1)
  for _, h in ipairs(hls) do
    pcall(vim.api.nvim_buf_set_extmark, S.buf, M.ns, h[1], h[2], { end_col = h[3], hl_group = h[4], priority = 100 })
  end
  M.decorate(S)
  M.place_cursor(S, win)
end

-- Selection, center and incident-edge highlights.
function M.decorate(S)
  local g = S.layout
  if not g then
    return
  end
  local function mark(row, b0, b1, hl, prio)
    pcall(vim.api.nvim_buf_set_extmark, S.buf, M.ns, row + S.offset, b0, { end_col = b1, hl_group = hl, priority = prio })
  end
  local c = g.nodes[S.center]
  if c and S.data.mode ~= "view" and S.data.mode ~= "inbox" and S.data.mode ~= "components" then
    mark(c.row, c.b0, c.b1, "AtomCenter", 150)
  end
  local n = g.nodes[S.selected]
  if n then
    for _, cell in ipairs(n.edges) do
      mark(cell[1], cell[2], cell[3], "AtomEdgeActive", 120)
    end
    mark(n.row, n.b0, n.b1, "AtomSelected", 200)
    if n.tb1 > n.tb0 then
      mark(n.title_row, n.tb0, n.tb1, "AtomSelectedTitle", 200)
    end
  end
end

function M.place_cursor(S, win)
  local n = S.layout and S.layout.nodes[S.selected]
  if not (win and n) then
    return
  end
  local pos = { n.row + S.offset + 1, n.b0 }
  S.expect = pos
  pcall(vim.api.nvim_win_set_cursor, win, pos)
  -- After a resize the window may still be scrolled sideways for the old
  -- layout; when the graph fits, show it from the left edge.
  if S.layout.width <= vim.api.nvim_win_get_width(win) then
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ leftcol = 0 })
    end)
  end
end

function M.select(S, id)
  if not id or not (S.layout and S.layout.nodes[id]) then
    return
  end
  S.selected = id
  if S.mode == "inbox" and S.layout.nodes[id] then
    S.inbox_pos = S.layout.nodes[id].row + 1
  end
  M.draw(S)
  M.save_soon(S)
end

-- The selected atom, or nil when the selection is a "+N more" group.
function M.atom(S)
  local n = S.layout and S.layout.nodes[S.selected]
  if n and n.more then
    return nil
  end
  return S.selected
end

-- ------------------------------------------------------------- detail window

function M.ensure_detail(S, gwin)
  if not M.config.detail_split then
    return nil
  end
  if S.dwin and vim.api.nvim_win_is_valid(S.dwin) then
    return S.dwin
  end
  if not (S.dbuf and vim.api.nvim_buf_is_valid(S.dbuf)) then
    S.dbuf = vim.api.nvim_create_buf(false, true)
    pcall(vim.api.nvim_buf_set_name, S.dbuf, "atomic://detail")
    vim.bo[S.dbuf].buftype = "nofile"
    vim.bo[S.dbuf].bufhidden = "hide"
    vim.bo[S.dbuf].swapfile = false
    vim.bo[S.dbuf].filetype = "atomicdetail"
    for _, lhs in ipairs({ "q", "<CR>", "<Esc>" }) do
      vim.keymap.set("n", lhs, function()
        local w = win_of(S)
        if w then
          vim.api.nvim_set_current_win(w)
        end
      end, { buffer = S.dbuf, nowait = true, desc = "atomic: back to the graph" })
    end
  end
  local ok, w = pcall(vim.api.nvim_open_win, S.dbuf, false, { split = "below", win = gwin, height = 8 })
  if not ok then
    return nil
  end
  S.dwin = w
  local wo = vim.wo[w][0]
  wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn = false, false, "no", "0"
  wo.wrap, wo.linebreak, wo.cursorline, wo.list, wo.spell = true, true, false, false, false
  wo.colorcolumn, wo.winfixheight = "", true
  vim.api.nvim_create_autocmd("WinClosed", { pattern = tostring(w), once = true, callback = function()
    if not S.closing_detail then
      S.detail_inline = true -- closed by hand: keep the detail inline until D
    end
    S.dwin = nil
  end })
  return w
end

function M.close_detail(S)
  if S.dwin and vim.api.nvim_win_is_valid(S.dwin) and #vim.api.nvim_tabpage_list_wins(0) > 1 then
    S.closing_detail = true
    pcall(vim.api.nvim_win_close, S.dwin, true)
    S.closing_detail = false
  end
  S.dwin = nil
end

function M.fill_detail(S, dwin, gwin, lines, hls)
  vim.wo[dwin][0].winbar = footer_bar(vim.api.nvim_win_get_width(dwin))
  vim.bo[S.dbuf].modifiable = true
  vim.api.nvim_buf_set_lines(S.dbuf, 0, -1, false, lines)
  vim.bo[S.dbuf].modifiable = false
  vim.api.nvim_buf_clear_namespace(S.dbuf, M.ns, 0, -1)
  for _, h in ipairs(hls) do
    pcall(vim.api.nvim_buf_set_extmark, S.dbuf, M.ns, h[1], h[2], { end_col = h[3], hl_group = h[4], priority = 100 })
  end
  -- Tall enough for the content, but never more than ~40% of the column.
  local total = vim.api.nvim_win_get_height(gwin) + vim.api.nvim_win_get_height(dwin)
  local want = math.max(4, math.min(#lines, math.floor(total * 0.4)))
  if vim.api.nvim_win_get_height(dwin) ~= want then
    pcall(vim.api.nvim_win_set_height, dwin, want)
  end
  pcall(vim.api.nvim_win_set_cursor, dwin, { 1, 0 })
end

function M.move(S, dir)
  if not S.layout then
    return
  end
  local id = render.nearest(S.layout.nodes, S.selected, dir)
  if id then
    M.select(S, id)
  end
end

-- Cursor moved by the user (mouse, search, flash, ...): select the node under it.
function M.on_cursor(S)
  local pos = vim.api.nvim_win_get_cursor(0)
  if S.expect and pos[1] == S.expect[1] and pos[2] == S.expect[2] then
    return
  end
  S.expect = nil
  if not S.layout then
    return
  end
  local id = render.node_at(S.layout.nodes, pos[1] - 1 - S.offset, pos[2])
  if id and id ~= S.selected then
    M.select(S, id)
  end
end

-- ------------------------------------------------------------- buffer & windows

local function setup_window(win)
  local wo = vim.wo[win][0]
  wo.wrap = false
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
  wo.cursorline = false
  wo.list = false
  wo.spell = false
  wo.colorcolumn = ""
  wo.sidescrolloff = 0
  wo.scrolloff = 3
end

local function ensure_buffer(S)
  if S.buf and vim.api.nvim_buf_is_valid(S.buf) then
    return S.buf
  end
  local buf = vim.api.nvim_create_buf(false, true)
  S.buf = buf
  pcall(vim.api.nvim_buf_set_name, buf, "atomic://graph" .. (vim.tbl_count(M.projects) > 1 and (":" .. vim.fn.fnamemodify(S.root, ":t")) or ""))
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "atomicgraph"
  require("atomic.actions").attach(S, buf)
  local group = vim.api.nvim_create_augroup("atomic_graph_" .. buf, { clear = true })
  vim.api.nvim_create_autocmd("CursorMoved", { group = group, buffer = buf, callback = function()
    M.on_cursor(S)
  end })
  vim.api.nvim_create_autocmd("BufWinEnter", { group = group, buffer = buf, callback = function()
    setup_window(vim.api.nvim_get_current_win())
  end })
  -- The detail window lives and dies with the graph's window.
  vim.api.nvim_create_autocmd("BufWinLeave", { group = group, buffer = buf, callback = function()
    vim.schedule(function()
      if vim.fn.bufwinid(buf) == -1 then
        M.close_detail(S)
      end
    end)
  end })
  vim.api.nvim_create_autocmd("QuitPre", { group = group, buffer = buf, callback = function()
    M.close_detail(S)
  end })
  vim.api.nvim_create_autocmd({ "VimResized", "WinResized" }, { group = group, callback = function()
    if win_of(S) then
      M.draw(S)
    end
  end })
  vim.api.nvim_create_autocmd("BufWipeout", { group = group, buffer = buf, callback = function()
    S.buf = nil
  end })
  return buf
end

local function is_editor_buf(buf)
  return buf and vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buflisted and vim.bo[buf].buftype == ""
end

-- Show the graph in the current window (or jump to a window already showing it).
-- opts.id: select that atom if visible, else recenter on it.
function M.open(root, opts)
  opts = opts or {}
  local S = M.get(root)
  local cur = vim.api.nvim_get_current_buf()
  if cur ~= S.buf and is_editor_buf(cur) then
    S.return_buf = cur
  end
  ensure_buffer(S)
  local w = vim.fn.bufwinid(S.buf)
  if w ~= -1 then
    vim.api.nvim_set_current_win(w)
  else
    vim.api.nvim_win_set_buf(0, S.buf)
    setup_window(0)
    if S.view_state then
      pcall(vim.fn.winrestview, S.view_state)
    end
  end
  if opts.center then
    if S.data then
      M.draw(S)
    end
    M.recenter(S, opts.center)
    return S
  end
  if opts.id then
    if S.data and S.data.nodes[opts.id] then
      S.selected = opts.id
    else
      S.want = opts.id
    end
  end
  M.draw(S) -- cached state immediately; refreshed data follows
  M.fetch(S)
  return S
end

-- Leave the graph for the editor buffer we came from.
function M.leave(S)
  S.view_state = vim.fn.winsaveview()
  local target = S.return_buf
  if not is_editor_buf(target) or target == S.buf then
    local alt = vim.fn.bufnr("#")
    target = is_editor_buf(alt) and alt or nil
  end
  if target then
    vim.api.nvim_win_set_buf(0, target)
  else
    vim.notify("no editor buffer to return to", vim.log.levels.INFO, { title = "atomic" })
  end
end

-- Open an atom for editing in the graph's window; the graph state stays put.
function M.edit(S, id, how)
  id = id or S.selected
  if not id then
    return
  end
  S.view_state = vim.fn.winsaveview()
  local path = vim.fn.fnameescape(M.atom_path(S, id))
  if how == "vsplit" then
    vim.cmd("rightbelow vsplit " .. path)
  else
    vim.cmd("edit " .. path)
  end
  -- Freshly opened: skip the metadata header to the first line of the body.
  local cur = vim.api.nvim_win_get_cursor(0)
  if cur[1] == 1 and cur[2] == 0 then
    local lines = vim.api.nvim_buf_get_lines(0, 0, 60, false)
    local delims = 0
    for i, l in ipairs(lines) do
      if vim.trim(l) == "%---" then
        delims = delims + 1
      elseif delims >= 2 and vim.trim(l) ~= "" then
        pcall(vim.api.nvim_win_set_cursor, 0, { i, 0 })
        break
      end
    end
  end
  S.return_buf = vim.api.nvim_get_current_buf()
  return S.return_buf
end

-- The main toggle: graph <-> atom editing.
function M.toggle()
  local buf = vim.api.nvim_get_current_buf()
  local S = M.state_for_buf(buf)
  if S then
    return M.leave(S)
  end
  local name = vim.api.nvim_buf_get_name(buf)
  local root = backend.root(name ~= "" and vim.fs.dirname(name) or nil)
  if not root then
    vim.notify("not inside an atomic project (no atomic.yaml above " .. (name ~= "" and name or vim.fn.getcwd()) .. ")",
      vim.log.levels.WARN, { title = "atomic" })
    return
  end
  local id = M.atom_id_of(buf, root)
  if id and vim.bo[buf].modified and M.config.autosave then
    vim.cmd("silent update")
  end
  M.open(root, { id = id })
end

return M
