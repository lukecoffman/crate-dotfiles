-- atomic: a graph-native atomic writing workspace for Neovim.
--
--   require("atomic").setup({
--     cmd = { "atom" },        -- backend CLI
--     toggle = "<leader>g",    -- graph <-> atom editing
--     split = "<leader>as",    -- (visual, in atom buffers) move selection into a new atom
--     depth = 2,               -- initial graph depth
--     autosave = true,         -- write a modified atom when toggling back to the graph
--     insert_on_new = true,    -- start in insert mode in a freshly created atom
--     viewer = true,           -- let previews open Sioyek (false: just build the PDF)
--     detail_split = true,     -- detail pane in its own split under the graph (D toggles)
--     ref_key = "<C-g>r",      -- (insert mode, .tex files) insert \ref to any label
--   })

local M = {}

M.config = {
  cmd = { "atom" },
  toggle = "<leader>g",
  split = "<leader>as",
  depth = 2,
  autosave = true,
  insert_on_new = true,
  viewer = true,
  detail_split = true,
  ref_key = "<C-g>r",
}

-- Every group links to a standard one, so the colorscheme decides the colors.
local HIGHLIGHTS = {
  AtomHeader = { link = "Title" },
  AtomDetailTitle = { link = "Title" },
  AtomListTitle = { link = "Normal" },
  AtomDim = { link = "Comment" },
  AtomHelp = { link = "Comment" },
  AtomKey = { link = "Special" },
  AtomTitle = { link = "Comment" },
  AtomExcerpt = { link = "Comment" },
  AtomEdge = { link = "NonText" },
  AtomEdgeWeak = { link = "NonText" },
  AtomEdgeAlt = { link = "DiagnosticHint" },
  AtomEdgeContra = { link = "DiagnosticError" },
  AtomEdgeOrder = { link = "Special" },
  AtomCenter = { underline = true, bold = true },
  AtomMarked = { link = "DiagnosticOk" },
  AtomStatus = { link = "Comment" },
  AtomStatusChecked = { link = "DiagnosticOk" },
  AtomStatusTentative = { link = "DiagnosticWarn" },
  AtomStatusOpen = { link = "DiagnosticInfo" },
  AtomTheorem = { link = "Function" },
  AtomDefinition = { link = "Type" },
  AtomProof = { link = "String" },
  AtomExample = { link = "Constant" },
  AtomQuestion = { link = "DiagnosticWarn" },
  AtomCalc = { link = "Number" },
  AtomNote = { link = "Identifier" },
  AtomIdea = { link = "DiagnosticHint" },
  AtomEdgeRef = { link = "Comment" },
  AtomMore = { link = "DiagnosticHint" },
  AtomProse = { link = "Normal" },
  AtomHeading = { link = "Title" },
}

local function get(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false })
end

local function blend(a, b, t)
  local out = 0
  for shift = 16, 0, -8 do
    local x, y = bit.band(bit.rshift(a, shift), 255), bit.band(bit.rshift(b, shift), 255)
    out = out + bit.lshift(math.floor(x + (y - x) * t + 0.5), shift)
  end
  return out
end

-- Groups drawn on a "chip" background: the colorscheme's own foreground, on
-- the background mixed slightly toward the text color.
local CHIPS = {
  "AtomTheorem", "AtomDefinition", "AtomProof", "AtomExample", "AtomQuestion", "AtomCalc", "AtomNote",
  "AtomIdea", "AtomProse", "AtomHeading", "AtomMarked", "AtomDim", "AtomMore",
  "AtomStatus", "AtomStatusChecked", "AtomStatusTentative", "AtomStatusOpen",
}

local function highlights()
  for name, spec in pairs(HIGHLIGHTS) do
    spec = vim.deepcopy(spec)
    spec.default = true
    vim.api.nvim_set_hl(0, name, spec)
  end
  -- Derived from the current colorscheme (recomputed on :colorscheme).
  local normal = get("Normal")
  local dark = vim.o.background == "dark"
  local bg = normal.bg or get("NormalFloat").bg or (dark and 0x1e1e1e or 0xf5f5f5)
  local fg = normal.fg or (dark and 0xd0d0d0 or 0x202020)
  local accent = get("Function").fg or get("Title").fg or fg
  local chip = blend(bg, fg, 0.10)
  vim.api.nvim_set_hl(0, "AtomChip", { fg = fg, bg = chip })
  for _, g in ipairs(CHIPS) do
    local h = get(g)
    vim.api.nvim_set_hl(0, g .. "Chip", { fg = h.fg or fg, bg = chip, bold = h.bold, italic = false })
  end
  vim.api.nvim_set_hl(0, "AtomSelected", { bg = blend(bg, accent, 0.38), bold = true })
  vim.api.nvim_set_hl(0, "AtomSelectedTitle", { fg = fg, bg = blend(bg, accent, 0.16) })
  vim.api.nvim_set_hl(0, "AtomPill", { fg = bg, bg = accent, bold = true })
  vim.api.nvim_set_hl(0, "AtomPillSoft", { fg = fg, bg = chip })
  vim.api.nvim_set_hl(0, "AtomRule", { fg = blend(bg, fg, 0.18) })
  vim.api.nvim_set_hl(0, "AtomCard", { fg = blend(bg, fg, 0.32) })
  local info = get("DiagnosticInfo").fg or accent
  vim.api.nvim_set_hl(0, "AtomEdgeActive", { fg = blend(bg, info, 0.75) })
end

local function project_root()
  local name = vim.api.nvim_buf_get_name(0)
  local S = require("atomic.graph").state_for_buf(vim.api.nvim_get_current_buf())
  if S then
    return S.root
  end
  local root = require("atomic.backend").root(name ~= "" and vim.fs.dirname(name) or nil)
  if not root then
    vim.notify("not inside an atomic project (no atomic.yaml found)", vim.log.levels.WARN, { title = "atomic" })
  end
  return root
end

-- The graph state for the current context, opening the graph if needed.
local function state()
  local root = project_root()
  return root and require("atomic.graph").get(root)
end

-- The atom a command should act on: the graph selection, or the current atom file.
local function current_atom(S)
  local G = require("atomic.graph")
  if G.state_for_buf(vim.api.nvim_get_current_buf()) then
    return S.selected
  end
  return G.atom_id_of(vim.api.nvim_get_current_buf(), S.root)
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  local backend = require("atomic.backend")
  local G = require("atomic.graph")
  local A = require("atomic.actions")
  backend.cmd = M.config.cmd
  G.config.depth = M.config.depth
  G.config.autosave = M.config.autosave
  G.config.insert_on_new = M.config.insert_on_new
  G.config.viewer = M.config.viewer
  G.config.detail_split = M.config.detail_split

  highlights()
  local group = vim.api.nvim_create_augroup("atomic", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = highlights })
  vim.api.nvim_create_autocmd("VimLeavePre", { group = group, callback = function()
    for _, S in pairs(G.projects) do
      G.save(S)
    end
  end })
  -- Atom buffers: a visual mapping to split the selection into a new atom.
  vim.api.nvim_create_autocmd("BufEnter", { group = group, pattern = "*.tex", callback = function(ev)
    if M.config.ref_key and not vim.b[ev.buf].atomic_ref and backend.root(vim.fs.dirname(ev.file)) then
      vim.b[ev.buf].atomic_ref = true
      vim.keymap.set("i", M.config.ref_key, A.insert_ref, { buffer = ev.buf, desc = "atomic: insert \\ref to a label" })
    end
  end })
  vim.api.nvim_create_autocmd("BufEnter", { group = group, pattern = "*/atoms/*.tex", callback = function(ev)
    if M.config.split and backend.root(vim.fs.dirname(ev.file)) and not vim.b[ev.buf].atomic_mapped then
      vim.b[ev.buf].atomic_mapped = true
      vim.keymap.set("x", M.config.split, ":AtomSplit<CR>", { buffer = ev.buf, silent = true, desc = "atomic: split selection into a new atom" })
    end
  end })

  local cmd = vim.api.nvim_create_user_command
  cmd("AtomGraph", function(o)
    local root = project_root()
    if root then
      G.open(root, o.args ~= "" and { center = o.args } or {})
    end
  end, { nargs = "?", desc = "Open the atom graph (optionally centered on ID)" })
  cmd("AtomGraphCurrent", function()
    local root = project_root()
    local id = root and G.atom_id_of(vim.api.nvim_get_current_buf(), root)
    if root then
      G.open(root, id and { center = id } or {})
    end
  end, { desc = "Open the atom graph centered on the current atom" })
  cmd("AtomToggle", G.toggle, { desc = "Toggle between the atom graph and the editor" })
  cmd("AtomNew", function(o)
    local S = state()
    if not S then
      return
    end
    if o.args == "" then
      return A.new(S, true)
    end
    local args = vim.list_extend({ "new" }, o.fargs)
    backend.act(S.root, args, function(data)
      S.want = data.id
      vim.cmd.edit(vim.fn.fnameescape(data.path))
    end)
  end, { nargs = "*", desc = "Create a standalone atom: :AtomNew [TYPE [TITLE]]" })
  cmd("AtomSearch", function()
    local S = state()
    if S then
      G.open(S.root)
      A.search(S)
    end
  end, { desc = "Search atoms and recenter the graph" })
  cmd("AtomPreview", function()
    local S = state()
    if S then
      local id = current_atom(S)
      local keep = S.selected
      S.selected = id
      A.preview(S, "atom")
      S.selected = keep
    end
  end, { desc = "Live preview of the current/selected atom" })
  cmd("AtomPreviewSelection", function()
    local S = state()
    if S then
      A.preview(S, "marked")
    end
  end, { desc = "Live preview of the marked atoms, in marking order" })
  cmd("AtomPreviewNeighborhood", function()
    local S = state()
    if S then
      A.preview(S, "neighborhood")
    end
  end, { desc = "Live preview of the graph neighborhood" })
  cmd("AtomPreviewView", function(o)
    local S = state()
    if not S then
      return
    end
    if o.args ~= "" then
      S.view = o.args
    end
    A.preview(S, "view")
  end, { nargs = "?", desc = "Live preview of a view (default: the active view)" })
  cmd("AtomPreviewStop", A.stop_previews, { desc = "Stop all live previews" })
  cmd("AtomStatus", function()
    local root = project_root()
    if root then
      A.status(root)
    end
  end, { desc = "Sync status of materialized views" })
  for name, sub in pairs({ AtomSync = "sync", AtomMaterialize = "materialize", AtomBuild = "build", AtomCheck = "check" }) do
    cmd(name, function(o)
      local root = project_root()
      if root then
        A.run_report(root, vim.list_extend({ sub }, o.fargs), sub == "check")
      end
    end, { nargs = "*", desc = "atom " .. sub })
  end
  cmd("AtomRef", A.insert_ref, { desc = "Insert \\ref{…} to any label in the project" })
  cmd("AtomOverview", function()
    local root = project_root()
    if root then
      local S = G.open(root)
      if S.mode ~= "components" then
        A.toggle_mode(S, "components")
      end
    end
  end, { desc = "All connected components, one card each" })
  cmd("AtomInbox", function()
    local root = project_root()
    if root then
      local S = G.open(root)
      if S.mode ~= "inbox" then
        A.toggle_inbox(S)
      end
    end
  end, { desc = "Atoms awaiting a decision" })
  cmd("AtomSplit", function(o)
    A.split(o.line1, o.line2)
  end, { range = true, desc = "Move/copy the selected lines of an atom into a new atom" })

  if M.config.toggle then
    vim.keymap.set("n", M.config.toggle, G.toggle, { desc = "atomic: graph <-> atom" })
  end
end

return M
