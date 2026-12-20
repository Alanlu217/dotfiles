-- A matcher ranks a fixed set of strings against a query, asynchronously.
-- Ranking is vim.fn.matchfuzzypos run in slices, so typing never blocks; file lists
-- come from `rg --files` (a Lua directory walk when rg is missing).
-- Matchers are created immediately and become usable later: while `loading`
-- is true, count() is 0 and filter() yields nothing; subscribers are notified
-- once loading finishes.
local util = require("core.util")

local M = {}

---@class core.Matcher
---@field loading boolean
---@field truncated boolean
---@field count fun(): integer
---@field filter fun(query: string, limit: integer, cb: fun(items: string[]))
---@field subscribe fun(fn: fun()) called when loading finishes
---@field dispose fun() stop work and drop subscribers
---@field cancel? fun() optional: the query changed while filter() was running
---@field hint? string optional: short note shown next to the count (e.g. a search mode)

--- An empty, still loading matcher: the shell that every kind shares. Matchers that are ready
--- at once (live grep, workspace symbols) set `loading = false` and replace what they need.
---@return core.Matcher
local function new()
  local m = { loading = true, truncated = false, disposed = false }
  local listeners = {}

  m.count = function()
    return 0
  end
  m.filter = function(_, _, cb)
    cb({})
  end
  m.subscribe = function(fn)
    listeners[#listeners + 1] = fn
  end
  m.dispose = function()
    m.disposed = true
    listeners = {}
  end
  m.finish = function()
    if m.disposed then
      return
    end
    m.loading = false
    for _, fn in ipairs(listeners) do
      fn()
    end
  end
  return m
end

M.new = new

local SLICE = 20000 -- items ranked per event-loop turn

--- Fuzzy ranking of `items`. matchfuzzypos is called on slices, yielding to the editor between
--- them; every slice's matches carry their scores, so slices merge exactly. Typing more of the
--- same query only has to look through the previous matches (a fuzzy match of "foo" is also a
--- match of "fo"), which turns most keystrokes into a search of a short list.
---@param m core.Matcher
---@param items string[]
---@param truncated? boolean
local function use_list(m, items, truncated)
  local run = 0
  local prev ---@type { query: string, matches: string[] }?

  m.count = function()
    return #items
  end
  m.cancel = function()
    run = run + 1
  end
  m.filter = function(query, limit, cb)
    run = run + 1
    local id = run
    if query == "" then
      prev = nil
      cb(vim.list_slice(items, 1, limit))
      return
    end

    local pool = items
    if prev and query:sub(1, #prev.query) == prev.query then
      pool = prev.matches
    end

    local found, i = {}, 1 -- found[k] = { string, score, original order }
    local function step()
      if id ~= run or m.disposed then
        cb({}) -- stale: the picker asks again for the newer query
        return
      end
      local last = math.min(i + SLICE - 1, #pool)
      local chunk = i == 1 and last == #pool and pool or vim.list_slice(pool, i, last)
      local res = vim.fn.matchfuzzypos(chunk, query)
      local strs, scores = res[1], res[3]
      for k = 1, #strs do
        found[#found + 1] = { strs[k], scores[k], #found }
      end
      i = last + 1
      if i <= #pool then
        vim.schedule(step)
        return
      end
      table.sort(found, function(a, b)
        if a[2] ~= b[2] then
          return a[2] > b[2]
        end
        return a[3] < b[3]
      end)
      local matches = {}
      for k, f in ipairs(found) do
        matches[k] = f[1]
      end
      prev = { query = query, matches = matches }
      cb(vim.list_slice(matches, 1, limit))
    end
    step()
  end
  m.truncated = truncated or false
end

---@param full string
---@param kind string?
---@return string?
local function resolve_kind(full, kind)
  if kind == "link" then -- keep links to files, never follow links to directories
    local st = vim.uv.fs_stat(full)
    return (st and st.type == "file") and "file" or nil
  end
  if kind == nil then
    local st = vim.uv.fs_lstat(full)
    if not st then
      return nil
    end
    return st.type == "link" and resolve_kind(full, "link") or st.type
  end
  return kind
end

--- Pure-Lua incremental directory walk; yields to the event loop every ~8ms.
---@param m core.Matcher
---@param root string
---@param opts { ignore: string[], hidden: boolean, max_files: integer }
---@param done fun(items: string[], truncated: boolean)
local function lua_scan(m, root, opts, done)
  local ignore = {}
  for _, name in ipairs(opts.ignore) do
    ignore[name] = true
  end
  local items, stack, truncated = {}, { "" }, false

  local function step()
    if m.disposed then
      return
    end
    local deadline = vim.uv.hrtime() + 8e6
    while #stack > 0 and not truncated and vim.uv.hrtime() < deadline do
      local rel = table.remove(stack)
      local dir = rel == "" and root or (root .. "/" .. rel)
      local req = vim.uv.fs_scandir(dir)
      while req do
        local name, kind = vim.uv.fs_scandir_next(req)
        if not name then
          break
        end
        if not ignore[name] and (opts.hidden or name:sub(1, 1) ~= ".") then
          local path = rel == "" and name or (rel .. "/" .. name)
          kind = resolve_kind(root .. "/" .. path, kind)
          if kind == "directory" then
            stack[#stack + 1] = path
          elseif kind == "file" then
            if #items >= opts.max_files then
              truncated = true
              break
            end
            items[#items + 1] = path
          end
        end
      end
    end

    if truncated or #stack == 0 then
      table.sort(items)
      done(items, truncated)
    else
      vim.schedule(step)
    end
  end

  vim.schedule(step)
end

---@param items string[]
---@return core.Matcher
function M.from_list(items)
  local m = new()
  vim.schedule(function()
    if m.disposed then
      return
    end
    use_list(m, items)
    m.finish()
  end)
  return m
end

---@param root string
---@param opts { ignore: string[], hidden: boolean, max_files: integer, respect_ignore?: boolean }
---@return string[] args for `rg --files`
function M.rg_args(opts)
  local args = { "rg", "--no-config", "--color=never", "--null" }
  if opts.hidden then
    args[#args + 1] = "--hidden"
  end
  if opts.respect_ignore == false then
    args[#args + 1] = "--no-ignore"
  end
  for _, name in ipairs(opts.ignore or {}) do
    args[#args + 1] = "--glob=!" .. name
  end
  return args
end

---@param root string
---@param opts { ignore: string[], hidden: boolean, max_files: integer, respect_ignore?: boolean }
---@return core.Matcher
function M.from_scan(root, opts)
  local m = new()

  local function fallback()
    lua_scan(m, root, opts, function(items, truncated)
      if m.disposed then
        return
      end
      use_list(m, items, truncated)
      m.finish()
    end)
  end

  if vim.fn.executable("rg") == 0 then
    util.notify("ripgrep (rg) not found: listing files with a slower Lua walk", vim.log.levels.WARN)
    vim.schedule(fallback)
    return m
  end

  local args = M.rg_args(opts)
  args[#args + 1] = "--files"
  local chunks = {}
  local ok = pcall(vim.system, args, {
    cwd = root,
    text = false,
    stdout = function(_, data)
      if data then
        chunks[#chunks + 1] = data
      end
    end,
  }, vim.schedule_wrap(function(res)
    if m.disposed then
      return
    end
    -- rg exits 1 when it found no files, 2 on errors (it still prints what it could read).
    local out = table.concat(chunks)
    if res.code ~= 0 and res.code ~= 1 and out == "" then
      return fallback()
    end
    local items = vim.split(out, "\0", { plain = true, trimempty = true })
    local truncated = #items > opts.max_files
    if truncated then
      items = vim.list_slice(items, 1, opts.max_files)
    end
    table.sort(items)
    use_list(m, items, truncated)
    m.finish()
  end))
  if not ok then
    vim.schedule(fallback)
  end
  return m
end

return M
