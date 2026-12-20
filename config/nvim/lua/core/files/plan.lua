-- Turns edited browser buffers into a list of filesystem actions and runs it.
--
-- Every rendered line starts with a hidden id ("/12 name"). Ids live in one registry,
-- so text yanked from one browser buffer and pasted into another keeps its meaning:
--   id, same place        nothing
--   id, other name/place  move (rename)
--   id twice              the first (or unchanged) one stays/moves, the rest are copies
--   id gone everywhere    delete
--   line without id       create (a trailing "/" makes a directory)
local fs = require("core.files.fs")

local M = {}

---@class core.files.Registered
---@field path string absolute path when it was rendered
---@field dir string
---@field name string
---@field type "directory"|"file"
---@field kind? core.files.Kind
---@field target? string symlink target

local registry = {} ---@type table<integer, core.files.Registered>
local last_id = 0

---@param dir string
---@param name string
---@param entry core.files.Entry
---@return integer
function M.register(dir, entry)
  last_id = last_id + 1
  registry[last_id] = {
    path = vim.fs.joinpath(dir, entry.name),
    dir = dir,
    name = entry.name,
    type = entry.type,
    kind = entry.kind,
    target = entry.target,
  }
  return last_id
end

---@param id integer
---@return core.files.Registered?
function M.get(id)
  return registry[id]
end

--- Split a buffer line into its id (if any) and the name text.
---@param line string
---@return integer? id, string name
function M.parse(line)
  local id, rest = line:match("^/(%d+) (.*)$")
  if id then
    return tonumber(id), rest
  end
  return nil, vim.trim(line)
end

---@param name string
---@return string? err
local function check_name(name)
  if name:sub(1, 1) == "/" then
    return ("absolute names are not supported: %s"):format(name)
  end
  for part in name:gmatch("[^/]+") do
    if part == "." or part == ".." then
      return ("'%s' is not allowed in a name: %s"):format(part, name)
    end
  end
end

---@param path string
---@param under string
---@return boolean
local function is_under(path, under)
  return path:sub(1, #under + 1) == under .. "/"
end

---@class core.files.Plan
---@field deletes string[]
---@field moves { src: string, dst: string }[]
---@field copies { src: string, dst: string }[] src is the final location of the original
---@field creates { path: string, dir: boolean }[]

---@param bufs { dir: string, ids: integer[], lines: string[] }[] every modified browser buffer
---@return core.files.Plan? plan, string? err
function M.build(bufs)
  local seen = {} ---@type table<integer, string[]>
  local creates, claimed = {}, {}

  for _, b in ipairs(bufs) do
    for _, line in ipairs(b.lines) do
      local id, name = M.parse(line)
      if name ~= "" then
        local is_dir = name:sub(-1) == "/"
        name = name:gsub("/+$", "")
        if name == "" then
          return nil, "empty name in " .. b.dir
        end
        local bad = check_name(name)
        if bad then
          return nil, bad
        end
        local dst = vim.fs.normalize(vim.fs.joinpath(b.dir, name))
        if claimed[dst] then
          return nil, ("two entries are named %s"):format(vim.fn.fnamemodify(dst, ":~"))
        end
        claimed[dst] = true
        if id and registry[id] then
          seen[id] = seen[id] or {}
          table.insert(seen[id], dst)
        else
          creates[#creates + 1] = { path = dst, dir = is_dir }
        end
      end
    end
  end

  local plan = { deletes = {}, moves = {}, copies = {}, creates = creates }
  local freed = {} -- paths that stop being occupied by what they hold now

  for _, b in ipairs(bufs) do
    for _, id in ipairs(b.ids) do
      local e = registry[id]
      if e and not seen[id] and e.dir == b.dir and not freed[e.path] then
        freed[e.path] = true
        plan.deletes[#plan.deletes + 1] = e.path
      end
    end
  end

  for id, dsts in pairs(seen) do
    local e = registry[id]
    local primary = 1
    for i, d in ipairs(dsts) do
      if d == e.path then
        primary = i
      end
    end
    if dsts[primary] ~= e.path then
      if not fs.exists(e.path) then
        return nil, ("source is gone: %s"):format(vim.fn.fnamemodify(e.path, ":~"))
      end
      freed[e.path] = true
      plan.moves[#plan.moves + 1] = { src = e.path, dst = dsts[primary] }
    end
    for i, d in ipairs(dsts) do
      if i ~= primary then
        if not fs.exists(e.path) then
          return nil, ("source is gone: %s"):format(vim.fn.fnamemodify(e.path, ":~"))
        end
        plan.copies[#plan.copies + 1] = { src = dsts[primary], dst = d }
      end
    end
  end

  table.sort(plan.deletes)
  table.sort(plan.moves, function(a, b) return a.dst < b.dst end)
  table.sort(plan.copies, function(a, b) return a.dst < b.dst end)
  table.sort(plan.creates, function(a, b) return a.path < b.path end)

  -- Targets must be free, or become free; nothing goes into itself.
  local function check_target(src, dst)
    if src and is_under(dst, src) then
      return ("cannot put %s inside itself"):format(vim.fn.fnamemodify(src, ":~"))
    end
    if fs.exists(dst) and not freed[dst] then
      return ("already exists: %s"):format(vim.fn.fnamemodify(dst, ":~"))
    end
  end
  for _, m in ipairs(plan.moves) do
    local err = check_target(m.src, m.dst)
    if err then
      return nil, err
    end
  end
  for _, c in ipairs(plan.copies) do
    local err = check_target(c.src, c.dst)
    if err then
      return nil, err
    end
  end
  for _, c in ipairs(plan.creates) do
    local err = check_target(nil, c.path)
    if err then
      return nil, err
    end
  end
  return plan
end

---@param plan core.files.Plan
---@return boolean
function M.is_empty(plan)
  return #plan.deletes + #plan.moves + #plan.copies + #plan.creates == 0
end

---@param plan core.files.Plan
---@return boolean
function M.only_creates(plan)
  return #plan.deletes + #plan.moves + #plan.copies == 0
end

---@param plan core.files.Plan
---@return string[]
function M.describe(plan)
  local function short(p)
    return vim.fn.fnamemodify(p, ":~:.")
  end
  local out = {}
  for _, p in ipairs(plan.deletes) do
    out[#out + 1] = "DELETE  " .. short(p)
  end
  for _, m in ipairs(plan.moves) do
    out[#out + 1] = ("MOVE    %s -> %s"):format(short(m.src), short(m.dst))
  end
  for _, c in ipairs(plan.copies) do
    out[#out + 1] = ("COPY    %s -> %s"):format(short(c.src), short(c.dst))
  end
  for _, c in ipairs(plan.creates) do
    out[#out + 1] = "CREATE  " .. short(c.path) .. (c.dir and "/" or "")
  end
  return out
end

--- Run the plan: deletes, moves (swaps and cycles go through a temporary name),
--- copies, creates. Stops at the first error.
---@param plan core.files.Plan
---@param hooks? { on_move?: fun(src: string, dst: string), on_delete?: fun(path: string) }
---@return integer done, string? err
function M.execute(plan, hooks)
  hooks = hooks or {}
  local applied = {} ---@type { src: string, dst: string }[]
  local done = 0

  -- Paths named in the plan describe the tree before any change. Earlier renames
  -- (of a parent directory, say) shift them.
  local function resolve(path)
    for _, r in ipairs(applied) do
      if path == r.src or is_under(path, r.src) then
        path = r.dst .. path:sub(#r.src + 1)
      end
    end
    return path
  end
  local function resolve_parent(path)
    return vim.fs.joinpath(resolve(vim.fs.dirname(path)), vim.fs.basename(path))
  end

  for _, p in ipairs(plan.deletes) do
    local path = resolve(p)
    local ok, err = fs.delete(path)
    if not ok then
      return done, ("delete %s: %s"):format(path, err)
    end
    if hooks.on_delete then
      hooks.on_delete(path)
    end
    done = done + 1
  end

  local pending = vim.deepcopy(plan.moves)
  local tmp_n = 0
  while #pending > 0 do
    local picked
    for i, m in ipairs(pending) do
      local blocked = false
      for j, other in ipairs(pending) do
        if i ~= j and other.src == m.dst then
          blocked = true
          break
        end
      end
      if not blocked then
        picked = i
        break
      end
    end
    if picked then
      local m = table.remove(pending, picked)
      local src, dst = resolve(m.src), resolve_parent(m.dst)
      local ok, err = fs.move(src, dst)
      if not ok then
        return done, ("move %s -> %s: %s"):format(src, dst, err)
      end
      applied[#applied + 1] = { src = src, dst = dst }
      if hooks.on_move then
        hooks.on_move(src, dst)
      end
      done = done + 1
    else
      -- Only cycles are left (a <-> b): park one source under a temporary name.
      tmp_n = tmp_n + 1
      local m = pending[1]
      local src = resolve(m.src)
      local tmp = ("%s.files-tmp-%d"):format(src, tmp_n)
      local ok, err = fs.move(src, tmp)
      if not ok then
        return done, ("move %s -> %s: %s"):format(src, tmp, err)
      end
      applied[#applied + 1] = { src = src, dst = tmp }
      if hooks.on_move then
        hooks.on_move(src, tmp)
      end
      m.src = tmp
    end
  end

  for _, c in ipairs(plan.copies) do
    local src, dst = resolve_parent(c.src), resolve_parent(c.dst)
    local ok, err = fs.copy(src, dst)
    if not ok then
      return done, ("copy %s -> %s: %s"):format(src, dst, err)
    end
    done = done + 1
  end

  for _, c in ipairs(plan.creates) do
    local path = resolve_parent(c.path)
    local ok, err = fs.create(path, c.dir)
    if not ok then
      return done, ("create %s: %s"):format(path, err)
    end
    done = done + 1
  end
  return done
end

return M
