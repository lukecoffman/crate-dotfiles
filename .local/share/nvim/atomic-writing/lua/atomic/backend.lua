-- Thin async wrapper around the `atom` CLI. All graph semantics live there.

local M = {}

M.cmd = { "atom" }

local function command(args)
  local full = vim.deepcopy(M.cmd)
  vim.list_extend(full, args)
  return full
end

M.command = command

-- Run `atom ARGS --json` asynchronously; cb(ok, data) where data is the decoded
-- JSON object, or { error = "..." } on failure.
function M.json(root, args, cb)
  local full = command(args)
  table.insert(full, "--json")
  local ok_spawn, err = pcall(vim.system, full, { cwd = root, text = true }, function(res)
    vim.schedule(function()
      local ok, data = pcall(vim.json.decode, res.stdout or "", { luanil = { object = true, array = true } })
      if not ok or type(data) ~= "table" then
        local msg = vim.trim((res.stderr or "") .. "\n" .. (res.stdout or ""))
        cb(false, { error = msg ~= "" and msg or ("atom exited with " .. res.code) })
        return
      end
      cb(data.ok ~= false and res.code == 0, data)
    end)
  end)
  if not ok_spawn then
    vim.schedule(function()
      cb(false, { error = "could not run " .. table.concat(M.cmd, " ") .. ": " .. tostring(err) })
    end)
  end
end

-- Run `atom ARGS` for its text output; cb(ok, text).
function M.text(root, args, cb)
  local ok_spawn, err = pcall(vim.system, command(args), { cwd = root, text = true }, function(res)
    vim.schedule(function()
      cb(res.code == 0, vim.trim((res.stdout or "") .. (res.stderr or "")))
    end)
  end)
  if not ok_spawn then
    vim.schedule(function()
      cb(false, "could not run " .. table.concat(M.cmd, " ") .. ": " .. tostring(err))
    end)
  end
end

-- One line that fits the command line, so quick actions never cause a
-- hit-enter prompt.
function M.oneline(msgs)
  local text = table.concat(msgs, "; "):gsub("\n+", " ")
  local max = vim.o.columns - 15
  return #text > max and (text:sub(1, max - 1) .. "…") or text
end

-- Report the messages of a mutating command; cb only on success.
-- opts.quiet: no message on success.
function M.act(root, args, cb, opts)
  M.json(root, args, function(ok, data)
    if not ok then
      vim.notify(data.error or table.concat(data.messages or {}, "\n"), vim.log.levels.ERROR, { title = "atomic" })
      return
    end
    if data.messages and #data.messages > 0 and not (opts and opts.quiet) then
      vim.notify(M.oneline(data.messages), vim.log.levels.INFO, { title = "atomic" })
    end
    if cb then
      cb(data)
    end
  end)
end

function M.root(path)
  path = (path and path ~= "") and path or vim.fn.getcwd()
  return vim.fs.root(path, "atomic.yaml")
end

return M
