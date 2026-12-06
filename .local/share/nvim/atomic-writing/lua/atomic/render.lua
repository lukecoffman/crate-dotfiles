-- Pure rendering: graph JSON (from `atom graph --json`) -> text lines, highlights
-- and node coordinates. No Neovim buffers are touched here.
--
-- Each layer from the backend becomes one row of two-line nodes:
--
--        ◐ T019        <- glyph + id (+ marked-order superscript)
--     Possible cha…    <- title, dimmed
--
-- Edges between adjacent layers are routed through a gap: a stem row, one
-- horizontal "track" per source whose edges bend, and an arrow row. Cells
-- store a direction bitmask so crossings and junctions become the right
-- box-drawing character. Edges between nodes that are not in adjacent rows
-- are not drawn (the detail pane lists every relation).

local M = {}

local U, D, L, R = 1, 2, 4, 8
local BOX = {
  [U] = "│", [D] = "│", [U + D] = "│", [L] = "─", [R] = "─", [L + R] = "─",
  [D + R] = "╭", [D + L] = "╮", [U + R] = "╰", [U + L] = "╯",
  [U + D + R] = "├", [U + D + L] = "┤", [D + L + R] = "┬", [U + L + R] = "┴",
  [U + D + L + R] = "┼",
}

-- Suggested edges (from \ref, not yet confirmed) are drawn dashed.
local DASH = { [U] = "┆", [D] = "┆", [U + D] = "┆", [L] = "┄", [R] = "┄", [L + R] = "┄" }

M.status_glyph = {
  checked = "●", done = "●", proved = "●",
  tentative = "◐", conjecture = "◐",
  open = "○",
  draft = "◌",
  scratch = "~",
  archived = "×",
}

M.status_hl = {
  checked = "AtomStatusChecked", done = "AtomStatusChecked", proved = "AtomStatusChecked",
  tentative = "AtomStatusTentative", conjecture = "AtomStatusTentative",
  open = "AtomStatusOpen",
}

M.type_hl = {
  theorem = "AtomTheorem", lemma = "AtomTheorem", claim = "AtomTheorem",
  definition = "AtomDefinition", proof = "AtomProof", example = "AtomExample",
  question = "AtomQuestion", calculation = "AtomCalc", note = "AtomNote", idea = "AtomIdea",
  prose = "AtomProse", heading = "AtomHeading",
}

local SUP = { ["0"] = "⁰", ["1"] = "¹", ["2"] = "²", ["3"] = "³", ["4"] = "⁴", ["5"] = "⁵", ["6"] = "⁶", ["7"] = "⁷", ["8"] = "⁸", ["9"] = "⁹" }

function M.superscript(n)
  return (tostring(n):gsub("%d", SUP))
end

function M.glyph(status)
  return M.status_glyph[status] or "•"
end

local function chars(s)
  return vim.fn.split(s or "", [[\zs]])
end

local function width(s)
  return vim.fn.strdisplaywidth(s or "")
end

function M.truncate(s, max)
  s = s or ""
  if max <= 0 then
    return ""
  end
  if width(s) <= max then
    return s
  end
  local out, w = {}, 0
  for _, ch in ipairs(chars(s)) do
    local cw = width(ch)
    if w + cw > max - 1 then
      break
    end
    out[#out + 1] = ch
    w = w + cw
  end
  return table.concat(out) .. "…"
end

-- A grid of single-display-cell strings with per-cell highlight groups.
local Canvas = {}
Canvas.__index = Canvas

function Canvas.new(h, w)
  local c = setmetatable({ h = h, w = w, ch = {}, hl = {}, mask = {}, over = {}, solid = {} }, Canvas)
  for r = 1, h do
    c.ch[r], c.hl[r], c.mask[r], c.over[r], c.solid[r] = {}, {}, {}, {}, {}
  end
  return c
end

function Canvas:inside(r, col)
  return r >= 1 and r <= self.h and col >= 1 and col <= self.w
end

function Canvas:line(r, col, bits, hl, edge)
  if not self:inside(r, col) then
    return
  end
  self.mask[r][col] = bit.bor(self.mask[r][col] or 0, bits)
  self.solid[r][col] = self.solid[r][col] or not self.dashed
  local cur = self.hl[r][col]
  if hl and (not cur or cur == "AtomEdgeRef" or (cur == "AtomEdgeWeak" and hl ~= "AtomEdgeRef")) then
    self.hl[r][col] = hl
  end
  if edge then
    edge[#edge + 1] = { r, col }
  end
end

function Canvas:arrow(r, col, ch, hl, edge)
  if not self:inside(r, col) then
    return
  end
  self.over[r][col] = ch
  self.hl[r][col] = hl
  if edge then
    edge[#edge + 1] = { r, col }
  end
end

-- Write text starting at display column col; wide characters take two cells.
function Canvas:text(r, col, s, hl)
  for _, ch in ipairs(chars(s)) do
    if self:inside(r, col) then
      self.ch[r][col], self.hl[r][col], self.mask[r][col], self.over[r][col] = ch, hl, nil, nil
      if width(ch) == 2 and self:inside(r, col + 1) then
        self.ch[r][col + 1], self.hl[r][col + 1], self.mask[r][col + 1], self.over[r][col + 1] = "", hl, nil, nil
        col = col + 1
      end
    end
    col = col + 1
  end
  return col
end

-- Lines plus highlight ranges in byte columns; also a function mapping
-- (row, display col) to a byte col.
function Canvas:finish()
  local lines, hls, bytecol = {}, {}, {}
  for r = 1, self.h do
    local parts, offs, b = {}, {}, 0
    local run_hl, run_start
    for col = 1, self.w do
      local ch = self.ch[r][col]
      if ch == nil then
        local m = self.mask[r][col]
        ch = self.over[r][col] or (m and ((not self.solid[r][col] and DASH[m]) or BOX[m])) or " "
      end
      offs[col] = b
      local hl = self.hl[r][col]
      if hl ~= run_hl then
        if run_hl then
          hls[#hls + 1] = { r - 1, run_start, b, run_hl }
        end
        run_hl, run_start = hl, b
      end
      parts[#parts + 1] = ch
      b = b + #ch
    end
    offs[self.w + 1] = b
    if run_hl then
      hls[#hls + 1] = { r - 1, run_start, b, run_hl }
    end
    lines[r] = (table.concat(parts):gsub("%s+$", ""))
    bytecol[r] = offs
  end
  return lines, hls, bytecol
end

local function edge_hl(e)
  if e.kind == "order" then
    return "AtomEdgeOrder"
  elseif e.kind == "ref" then
    return "AtomEdgeRef"
  elseif e.rel == "contradicts" then
    return "AtomEdgeContra"
  elseif e.rel == "alternative_to" then
    return "AtomEdgeAlt"
  elseif e.rel == "related" or e.rel == "merged_into" or e.rel == "split_from" then
    return "AtomEdgeWeak"
  end
  return "AtomEdge"
end

-- data: graph JSON. opts: { width, marked = {id=index}, selected, sequence_index = bool, title_max }
-- Returns { lines, hls, nodes = {id = {row, col, w, anchor, b0, b1, title_row}}, undrawn, width }
function M.graph(data, opts)
  local rows = vim.deepcopy(data.rows or {})
  local nodes = setmetatable({}, { __index = data.nodes or {} })
  local marked = opts.marked or {}
  local avail = math.max(20, (opts.width or 80) - 2)
  local more = {} -- pseudo node id -> atom ids folded into it
  local seqpos = {}
  if opts.sequence_index then
    for i, id in ipairs(data.sequence or {}) do
      seqpos[id] = i
    end
  end

  -- 1. Node boxes. A row that is too wide for the window degrades in stages:
  -- shorter titles (down to MIN_TITLE), then ids only with tighter spacing,
  -- then the atoms farthest from the center fold into one "+N more" node.
  local MIN_TITLE = 8
  local box, row_of, rowwidth, rowgap = {}, {}, {}, {}
  local function make_box(id, tmax)
    local n = nodes[id] or { status = "", title = "" }
    local label
    if n.more then
      label = "+" .. #more[id] .. " more"
    else
      label = M.glyph(n.status) .. " " .. id
      if seqpos[id] then
        label = seqpos[id] .. ". " .. label
      end
      if marked[id] then
        label = label .. M.superscript(marked[id])
      end
    end
    label = " " .. label .. " " -- drawn as a chip
    local title = n.more and "" or M.truncate(n.title or "", tmax)
    local w = math.max(width(label), width(title), 3)
    return { label = label, title = title, w = w, prefix = (not n.more and seqpos[id]) and (seqpos[id] .. ". ") or "" }
  end
  local function measure(row, tmax, gap)
    local total = gap * math.max(#row - 1, 0)
    for _, id in ipairs(row) do
      total = total + make_box(id, tmax).w
    end
    return total
  end
  for k, row in ipairs(rows) do
    local tmax, gap = opts.title_max or 22, 4
    while measure(row, tmax, gap) > avail do
      if tmax > MIN_TITLE then
        tmax = math.max(MIN_TITLE, tmax - 4)
      elseif gap > 3 then
        gap = 3
      elseif tmax > 0 then
        tmax, gap = 0, 2
      else
        break
      end
    end
    if measure(row, tmax, gap) > avail then
      local pos = {}
      for i, id in ipairs(row) do
        pos[id] = i
      end
      local ranked = vim.deepcopy(row)
      table.sort(ranked, function(a, b)
        local da = a == data.center and -1 or (nodes[a] and nodes[a].dist) or 99
        local db = b == data.center and -1 or (nodes[b] and nodes[b].dist) or 99
        return da == db and pos[a] < pos[b] or da < db
      end)
      local mid = "+more" .. k
      nodes[mid] = { more = true, status = "", title = "", type = "", out = {}, ["in"] = {}, views = {} }
      local keep = {}
      for n = #ranked - 1, 1, -1 do
        keep = vim.list_slice(ranked, 1, n)
        more[mid] = vim.list_slice(ranked, n + 1)
        table.sort(keep, function(a, b)
          return pos[a] < pos[b]
        end)
        if measure(vim.list_extend(vim.deepcopy(keep), { mid }), tmax, gap) <= avail then
          break
        end
      end
      row = vim.list_extend(keep, { mid })
      rows[k] = row
    end
    for _, id in ipairs(row) do
      box[id] = make_box(id, tmax)
      row_of[id] = k
    end
    rowwidth[k], rowgap[k] = measure(row, tmax, gap), gap
  end
  local W = avail
  for _, w in ipairs(rowwidth) do
    W = math.max(W, w)
  end

  -- Edges into atoms folded away point at their "+N more" node instead.
  local folded = {}
  for mid, ids in pairs(more) do
    for _, id in ipairs(ids) do
      folded[id] = mid
    end
  end
  local edges, seen_edge = {}, {}
  for _, e in ipairs(data.edges or {}) do
    local from, to = folded[e.from] or e.from, folded[e.to] or e.to
    local key = from .. ">" .. to
    if from ~= to and not seen_edge[key] then
      seen_edge[key] = true
      edges[#edges + 1] = (from == e.from and to == e.to) and e or vim.tbl_extend("force", e, { from = from, to = to })
    end
  end

  -- 2. Classify edges: between adjacent rows, same row and adjacent, or undrawn.
  local index_in_row = {}
  for _, row in ipairs(rows) do
    for i, id in ipairs(row) do
      index_in_row[id] = i
    end
  end
  local between, sameline, undrawn = {}, {}, 0
  for _, e in ipairs(edges) do
    local ka, kb = row_of[e.from], row_of[e.to]
    if ka and kb then
      if math.abs(ka - kb) == 1 then
        local top = math.min(ka, kb)
        between[top] = between[top] or {}
        table.insert(between[top], e)
      elseif ka == kb and math.abs(index_in_row[e.from] - index_in_row[e.to]) == 1 then
        sameline[#sameline + 1] = e
      else
        undrawn = undrawn + 1
      end
    end
  end

  -- 3. Columns: the center's row is centered; other rows (outward from it)
  -- shift toward the nodes they connect to, so simple chains run straight.
  local function place(k, start)
    local col = start
    for _, id in ipairs(rows[k]) do
      local b = box[id]
      b.col = col
      b.anchor = col + math.floor((b.w - 1) / 2)
      col = col + b.w + rowgap[k]
    end
  end
  local center_row = row_of[data.center] or 1
  local order = {}
  for k = 1, #rows do
    order[#order + 1] = k
  end
  table.sort(order, function(a, b)
    local da, db = math.abs(a - center_row), math.abs(b - center_row)
    return da == db and a < b or da < db
  end)
  local placed = {}
  for _, k in ipairs(order) do
    local start = 1 + math.floor((W - rowwidth[k]) / 2)
    place(k, start)
    local pairs_ = {} -- {own node, placed neighbour}
    for _, e in ipairs(edges) do
      local a, b = e.from, e.to
      if row_of[b] == k then
        a, b = b, a
      end
      if row_of[a] == k and row_of[b] and placed[row_of[b]] and math.abs(row_of[b] - k) == 1 then
        pairs_[#pairs_ + 1] = { a, b }
      end
    end
    if #pairs_ > 0 then
      local sum = 0
      for _, ab in ipairs(pairs_) do
        sum = sum + box[ab[2]].anchor - box[ab[1]].anchor
      end
      local base = math.floor(sum / #pairs_ + 0.5)
      -- Near the barycenter, prefer the shift that makes most edges exactly vertical.
      local best, best_key
      -- Lines one or two columns apart read as a single tangled line: avoid them.
      for _, d in ipairs({ 0, -1, 1, -2, 2, -3, 3, -4, 4, -5, 5, -6, 6 }) do
        local s = math.max(1, math.min(start + base + d, W - rowwidth[k] + 1))
        local aligned, near = 0, 0
        for _, ab in ipairs(pairs_) do
          local gapx = math.abs(box[ab[2]].anchor - box[ab[1]].anchor - (s - start))
          if gapx == 0 then
            aligned = aligned + 1
          elseif gapx <= 2 then
            near = near + 1
          end
        end
        for _, own in ipairs(rows[k]) do -- also against every placed neighbour column
          local ax = box[own].anchor + (s - start)
          for kk in pairs(placed) do
            if math.abs(kk - k) == 1 then
              for _, other in ipairs(rows[kk]) do
                local gapx = math.abs(box[other].anchor - ax)
                if gapx > 0 and gapx <= 2 then
                  near = near + 1
                end
              end
            end
          end
        end
        local key = aligned * 10 - near * 6 - math.abs(d)
        if not best_key or key > best_key then
          best, best_key = s, key
        end
      end
      place(k, best)
    end
    placed[k] = true
  end

  -- 4. Tracks per gap: one per top node whose edges bend; non-overlapping
  -- spans share a track.
  local gaps = {}
  for k = 1, #rows - 1 do
    local spans = {}
    for _, e in ipairs(between[k] or {}) do
      local a = row_of[e.from] == k and e.from or e.to
      local b = a == e.from and e.to or e.from
      local ax, bx = box[a].anchor, box[b].anchor
      if ax ~= bx then
        local s = spans[a] or { id = a, lo = ax, hi = ax }
        s.lo, s.hi = math.min(s.lo, bx), math.max(s.hi, bx)
        spans[a] = s
      end
    end
    local list = vim.tbl_values(spans)
    table.sort(list, function(x, y)
      if x.lo ~= y.lo then
        return x.lo < y.lo
      end
      return x.id < y.id
    end)
    local track_end, track_of = {}, {}
    for _, s in ipairs(list) do
      local t = 1
      while track_end[t] and track_end[t] >= s.lo - 1 do
        t = t + 1
      end
      track_end[t] = s.hi
      track_of[s.id] = t
    end
    gaps[k] = { tracks = #track_end, track_of = track_of }
  end

  -- 5. Row positions (1-based canvas rows).
  local y, top = 1, {}
  for k = 1, #rows do
    top[k] = y
    y = y + 2
    if k < #rows then
      y = y + 2 + gaps[k].tracks
    end
  end
  local H = math.max(y - 1, 1)
  local cv = Canvas.new(H, W)

  -- 6. Edges.
  local edge_cells = {} -- node id -> list of cell lists
  local function remember(cells, a, b)
    edge_cells[a] = edge_cells[a] or {}
    edge_cells[b] = edge_cells[b] or {}
    table.insert(edge_cells[a], cells)
    table.insert(edge_cells[b], cells)
  end
  for k = 1, #rows - 1 do
    local stem = top[k] + 2
    local arrow_row = stem + 1 + gaps[k].tracks
    for _, e in ipairs(between[k] or {}) do
      cv.dashed = e.kind == "ref"
      local a = row_of[e.from] == k and e.from or e.to -- the top node
      local b = a == e.from and e.to or e.from
      local down = a == e.from
      local hl = edge_hl(e)
      local cells = {}
      local ax, bx = box[a].anchor, box[b].anchor
      if ax == bx then
        for r = stem, arrow_row do
          cv:line(r, ax, U + D, hl, cells)
        end
      else
        local ty = stem + gaps[k].track_of[a]
        for r = stem, ty - 1 do
          cv:line(r, ax, U + D, hl, cells)
        end
        local dir = bx > ax and R or L
        cv:line(ty, ax, U + dir, hl, cells)
        local step = bx > ax and 1 or -1
        for c = ax + step, bx - step, step do
          cv:line(ty, c, L + R, hl, cells)
        end
        cv:line(ty, bx, (dir == R and L or R) + D, hl, cells)
        for r = ty + 1, arrow_row do
          cv:line(r, bx, U + D, hl, cells)
        end
      end
      if down then
        cv:arrow(arrow_row, bx, "▼", hl, cells)
      else
        cv:arrow(stem, ax, "▲", hl, cells)
      end
      remember(cells, a, b)
    end
  end
  for _, e in ipairs(sameline) do
    cv.dashed = e.kind == "ref"
    local left = index_in_row[e.from] < index_in_row[e.to] and e.from or e.to
    local right = left == e.from and e.to or e.from
    local r = top[row_of[left]]
    local bl, br = box[left], box[right]
    local c0 = bl.col + math.floor((bl.w - width(bl.label)) / 2) + width(bl.label) + 1
    local c1 = br.col + math.floor((br.w - width(br.label)) / 2) - 2
    local hl, cells = edge_hl(e), {}
    if c1 - c0 < 1 then
      undrawn = undrawn + 1
      goto next_edge
    end
    for c = c0, c1 do
      cv:line(r, c, L + R, hl, cells)
    end
    if e.from == left then
      cv:arrow(r, c1, "▶", hl, cells)
    else
      cv:arrow(r, c0, "◀", hl, cells)
    end
    remember(cells, left, right)
    ::next_edge::
  end

  cv.dashed = false

  -- 7. Node text (drawn last, over any edge).
  local out_nodes = {}
  for k, row in ipairs(rows) do
    for _, id in ipairs(row) do
      local b, n = box[id], nodes[id] or {}
      local lc = b.col + math.floor((b.w - width(b.label)) / 2)
      local tc = b.col + math.floor((b.w - width(b.title)) / 2)
      local r = top[k]
      local c = lc
      if n.more then
        cv:text(r, c, b.label, "AtomMoreChip")
        out_nodes[id] = { row = r, col = lc, label_w = width(b.label), title_row = r + 1, title_col = tc, title_w = 0, anchor = b.anchor, more = more[id] }
        goto continue
      end
      c = cv:text(r, c, " ", "AtomChip")
      if b.prefix ~= "" then
        c = cv:text(r, c, b.prefix, "AtomDimChip")
      end
      local glyph_hl = n.archived and "AtomDim" or M.status_hl[n.status] or "AtomStatus"
      c = cv:text(r, c, M.glyph(n.status), glyph_hl .. "Chip")
      c = cv:text(r, c, " ", "AtomChip")
      local id_hl = n.archived and "AtomDim" or (M.type_hl[n.type] or "AtomProse")
      if marked[id] then
        id_hl = "AtomMarked"
      end
      c = cv:text(r, c, id, id_hl .. "Chip")
      if marked[id] then
        c = cv:text(r, c, M.superscript(marked[id]), "AtomMarkedChip")
      end
      cv:text(r, c, " ", "AtomChip")
      cv:text(r + 1, tc, b.title, "AtomTitle")
      out_nodes[id] = { row = r, col = lc, label_w = width(b.label), title_row = r + 1, title_col = tc, title_w = width(b.title), anchor = b.anchor }
      ::continue::
    end
  end

  local lines, hls, bytecol = cv:finish()
  local function bc(r, col)
    local offs = bytecol[r]
    return offs[math.min(col, #offs)] or 0
  end
  for id, nd in pairs(out_nodes) do
    nd.b0, nd.b1 = bc(nd.row, nd.col), bc(nd.row, nd.col + nd.label_w)
    nd.tb0, nd.tb1 = bc(nd.title_row, nd.title_col), bc(nd.title_row, nd.title_col + nd.title_w)
    nd.row, nd.title_row = nd.row - 1, nd.title_row - 1 -- 0-based lines
    nd.edges = {}
    for _, cells in ipairs(edge_cells[id] or {}) do
      for _, rc in ipairs(cells) do
        table.insert(nd.edges, { rc[1] - 1, bc(rc[1], rc[2]), bc(rc[1], rc[2] + 1) })
      end
    end
  end
  return { lines = lines, hls = hls, nodes = out_nodes, undrawn = undrawn, width = W, more = more }
end

local function age(seconds)
  if seconds < 3600 then
    return math.max(1, math.floor(seconds / 60)) .. "m ago"
  elseif seconds < 86400 then
    return math.floor(seconds / 3600) .. "h ago"
  end
  return math.floor(seconds / 86400) .. "d ago"
end

local REASON_HL = { island = "AtomMore", open = "AtomStatusOpen", scratch = "AtomDim" }

-- One line per atom (the inbox): glyph, id, title, age and why it is listed.
function M.list(data, opts)
  local nodes, lines, hls, out = data.nodes or {}, {}, {}, {}
  local now = opts.now or os.time()
  local avail = math.max(30, (opts.width or 80) - 2)
  local idw = 4
  for _, row in ipairs(data.rows or {}) do
    idw = math.max(idw, #row[1])
  end
  for k, row in ipairs(data.rows or {}) do
    local id = row[1]
    local n = nodes[id] or {}
    local glyph = M.glyph(n.status)
    local meta = age(now - (n.mtime or now)) .. " · " .. table.concat(n.reasons or {}, ", ")
    local head = ("  %s %-" .. idw .. "s   "):format(glyph, id)
    local tmax = avail - width(head) - width(meta) - 3
    local title = M.truncate(n.title ~= "" and n.title or "(untitled)", math.max(tmax, 8))
    local pad = math.max(2, avail - width(head) - width(title) - width(meta))
    local line = head .. title .. string.rep(" ", pad) .. meta
    lines[k] = line
    local g0 = 2
    local i0 = g0 + #glyph + 1
    local t0 = #head
    hls[#hls + 1] = { k - 1, g0 - 1, i0 + #id + 1, "AtomChip" }
    hls[#hls + 1] = { k - 1, g0, g0 + #glyph, (M.status_hl[n.status] or "AtomStatus") .. "Chip" }
    hls[#hls + 1] = { k - 1, i0, i0 + #id, (M.type_hl[n.type] or "AtomProse") .. "Chip" }
    hls[#hls + 1] = { k - 1, t0, t0 + #title, "AtomListTitle" }
    local m0 = #line - #meta
    local age_s = meta:match("^(.-) · ") or ""
    hls[#hls + 1] = { k - 1, m0, m0 + #age_s, "AtomDim" }
    local p0 = m0 + #age_s + #" · "
    for _, r in ipairs(n.reasons or {}) do
      local a = line:find(r, p0 + 1, true)
      if a then
        hls[#hls + 1] = { k - 1, a - 1, a - 1 + #r, REASON_HL[r] or "AtomDim" }
      end
    end
    out[id] = { row = k - 1, col = 3, label_w = width(glyph .. " " .. id), anchor = 3, b0 = g0, b1 = i0 + #id,
      title_row = k - 1, title_col = 0, title_w = 0, tb0 = t0, tb1 = t0 + #title, edges = {} }
  end
  return { lines = lines, hls = hls, nodes = out, undrawn = 0, width = avail, more = {} }
end

-- The overview: every connected component as a small graph in a rounded card,
-- cards flowing left to right and wrapping; single unlinked atoms share one
-- "islands" card. Node coordinates are global, so h/j/k/l move across cards.
function M.cards(data, opts)
  local W = math.max(30, (opts.width or 80) - 2)
  local inner_max = math.min(W - 4, math.max(64, math.floor(W * 0.6)))
  local now = opts.now or os.time()
  local blocks = {}

  local function trim(g)
    local lead = math.huge
    for _, l in ipairs(g.lines) do
      if l:find("%S") then
        lead = math.min(lead, #l:match("^ *"))
      end
    end
    lead = lead == math.huge and 0 or lead
    local lines, w = {}, 0
    for i, l in ipairs(g.lines) do
      lines[i] = l:sub(lead + 1)
      w = math.max(w, width(lines[i]))
    end
    return lines, w, lead
  end

  for ci, c in ipairs(data.cards or {}) do
    local g = M.graph({ rows = c.rows, edges = c.edges, nodes = data.nodes, center = c.hub },
      { width = inner_max + 2, marked = opts.marked, title_max = 16 })
    local lines, w, lead = trim(g)
    -- "+N more" ids are per graph; make them unique across cards.
    local nodes, more = {}, {}
    for id, n in pairs(g.nodes) do
      local key = n.more and ("+c" .. ci .. id) or id
      nodes[key] = n
      if n.more then
        more[key] = n.more
      end
    end
    local caption = ("%d atoms%s · %s"):format(c.size, c.shown < c.size and (" (" .. c.shown .. " shown)") or "", age(now - c.mtime))
    blocks[#blocks + 1] = { lines = lines, hls = g.hls, nodes = nodes, more = more, lead = lead,
      w = math.max(w, width(caption) + 2), caption = caption }
  end

  if #(data.islands or {}) > 0 then
    local lines, hls, nodes = {}, {}, {}
    local idw = 4
    for _, id in ipairs(data.islands) do
      idw = math.max(idw, #id)
    end
    -- Several columns when there are many islands (at most 8 per column).
    local TITLE, GAP = 26, 3
    local entry_w = idw + 5 + TITLE
    local ncols = math.max(1, math.min(math.ceil(#data.islands / 8), math.floor((W - 4 + GAP) / (entry_w + GAP))))
    local per_col = math.ceil(#data.islands / ncols)
    for k, id in ipairs(data.islands) do
      local r, colno = (k - 1) % per_col, math.floor((k - 1) / per_col)
      local n = data.nodes[id] or {}
      local glyph = M.glyph(n.status)
      local chip = " " .. glyph .. " " .. id .. string.rep(" ", idw - #id) .. " "
      local title = M.truncate(n.title ~= "" and n.title or "(untitled)", TITLE)
      local cell = chip .. " " .. title
      local prefix = lines[r + 1] or ""
      if colno > 0 then
        prefix = prefix .. string.rep(" ", colno * (entry_w + GAP) - width(prefix))
      end
      local b = #prefix
      lines[r + 1] = prefix .. cell
      local x = width(prefix)
      local g0 = b + 1
      hls[#hls + 1] = { r, b, b + #chip, "AtomChip" }
      hls[#hls + 1] = { r, g0, g0 + #glyph, (M.status_hl[n.status] or "AtomStatus") .. "Chip" }
      hls[#hls + 1] = { r, g0 + #glyph + 1, g0 + #glyph + 1 + #id, (M.type_hl[n.type] or "AtomProse") .. "Chip" }
      hls[#hls + 1] = { r, b + #chip + 1, #lines[r + 1], "AtomTitle" }
      nodes[id] = { row = r, col = x, label_w = width(chip), anchor = x + 1, b0 = b, b1 = b + #chip,
        title_row = r, title_col = x + width(chip) + 1, title_w = width(title), tb0 = b + #chip + 1, tb1 = #lines[r + 1], edges = {} }
    end
    local caption = ("islands · %d unlinked"):format(#data.islands)
    local w = 0
    for _, l in ipairs(lines) do
      w = math.max(w, width(l))
    end
    blocks[#blocks + 1] = { lines = lines, hls = hls, nodes = nodes, more = {}, lead = 0,
      w = math.max(w, width(caption) + 2), caption = caption, islands = true }
  end

  -- Flow the cards into grid rows.
  local out_lines, out_hls, out_nodes, out_more = {}, {}, {}, {}
  local grid, cur, used = {}, {}, 0
  for _, b in ipairs(blocks) do
    local bw = b.w + 4
    if #cur > 0 and used + 2 + bw > W then
      grid[#grid + 1], cur, used = cur, {}, 0
    end
    used = used + (#cur > 0 and 2 or 0) + bw
    cur[#cur + 1] = b
  end
  if #cur > 0 then
    grid[#grid + 1] = cur
  end

  for _, gr in ipairs(grid) do
    local height = 0
    for _, b in ipairs(gr) do
      height = math.max(height, #b.lines)
    end
    local base = #out_lines -- 0-based line index of this grid row's top border
    for li = 0, height + 1 do
      local line, x = "", 0
      for bi, b in ipairs(gr) do
        if bi > 1 then
          line, x = line .. "  ", x + 2
        end
        local row_line = base + li
        if li == 0 then
          local cap = " " .. b.caption .. " "
          local fill = b.w + 2 - 1 - width(cap)
          local start = #line
          line = line .. "╭─" .. cap .. string.rep("─", math.max(fill, 0)) .. "╮"
          out_hls[#out_hls + 1] = { row_line, start, #line, "AtomCard" }
          out_hls[#out_hls + 1] = { row_line, start + #"╭─", start + #"╭─" + #cap, b.islands and "AtomMore" or "AtomKey" }
        elseif li == height + 1 then
          local start = #line
          line = line .. "╰" .. string.rep("─", b.w + 2) .. "╯"
          out_hls[#out_hls + 1] = { row_line, start, #line, "AtomCard" }
        else
          local l = b.lines[li] or ""
          local start = #line
          line = line .. "│ "
          out_hls[#out_hls + 1] = { row_line, start, #line, "AtomCard" }
          local shift = #line
          b.shift = b.shift or {}
          b.shift[li - 1] = shift -- local 0-based line -> byte shift
          line = line .. l .. string.rep(" ", b.w - width(l))
          local s2 = #line
          line = line .. " │"
          out_hls[#out_hls + 1] = { row_line, s2, #line, "AtomCard" }
        end
        b.x = b.x or (x + 2)
        x = x + b.w + 4
      end
      out_lines[#out_lines + 1] = line
    end
    for _, b in ipairs(gr) do
      local function sh(r)
        return (b.shift and b.shift[r]) or 0
      end
      for _, h in ipairs(b.hls) do
        local r = h[1]
        out_hls[#out_hls + 1] = { base + 1 + r, math.max(0, h[2] - b.lead) + sh(r), math.max(0, h[3] - b.lead) + sh(r), h[4] }
      end
      for id, n in pairs(b.nodes) do
        local edges = {}
        for _, cell in ipairs(n.edges or {}) do
          edges[#edges + 1] = { base + 1 + cell[1], cell[2] - b.lead + sh(cell[1]), cell[3] - b.lead + sh(cell[1]) }
        end
        out_nodes[id] = vim.tbl_extend("force", n, {
          row = base + 1 + n.row, col = n.col - b.lead + b.x, title_row = base + 1 + n.title_row,
          b0 = n.b0 - b.lead + sh(n.row), b1 = n.b1 - b.lead + sh(n.row),
          tb0 = n.tb0 - b.lead + sh(n.title_row), tb1 = n.tb1 - b.lead + sh(n.title_row), edges = edges,
        })
      end
      for k, v in pairs(b.more) do
        out_more[k] = v
      end
    end
    out_lines[#out_lines + 1] = ""
  end
  return { lines = out_lines, hls = out_hls, nodes = out_nodes, more = out_more, undrawn = 0, width = W }
end

-- Spatial navigation: nearest node in a direction ("h", "j", "k", "l").
function M.nearest(nodes, from, dir)
  local cur = nodes[from]
  if not cur then
    return nil
  end
  local cx = cur.col + cur.label_w / 2
  local best, best_score
  for id, n in pairs(nodes) do
    if id ~= from then
      local dy = n.row - cur.row
      local dx = (n.col + n.label_w / 2) - cx
      local score
      -- Vertical moves weigh both distances (a line is about four columns
      -- tall on screen), so j/k stay in the column instead of jumping sideways.
      if dir == "j" and dy > 0 then
        score = dy * 4 + math.abs(dx)
      elseif dir == "k" and dy < 0 then
        score = -dy * 4 + math.abs(dx)
      elseif dir == "l" and dx > 0 then
        score = dx + math.abs(dy) * 8
      elseif dir == "h" and dx < 0 then
        score = -dx + math.abs(dy) * 8
      end
      if score and (not best_score or score < best_score or (score == best_score and id < best)) then
        best, best_score = id, score
      end
    end
  end
  return best
end

-- Which node (if any) is at a 0-based line / byte column.
function M.node_at(nodes, line, bytecol)
  for id, n in pairs(nodes) do
    if (line == n.row and bytecol >= n.b0 and bytecol < n.b1) or (line == n.title_row and bytecol >= n.tb0 and bytecol < n.tb1) then
      return id
    end
  end
end

return M
