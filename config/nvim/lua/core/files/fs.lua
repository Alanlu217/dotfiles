-- Filesystem primitives for the file browser: listing, create, copy, move, delete.
-- Synchronous libuv calls; every function returns `true` or `nil, err`.
local uv = vim.uv

local M = {}

---@param path string
---@return boolean
function M.exists(path)
  return uv.fs_lstat(path) ~= nil
end

---@param path string
---@return boolean
function M.is_dir(path)
  local st = uv.fs_stat(path)
  return st ~= nil and st.type == "directory"
end

---@alias core.files.Kind "directory"|"file"|"executable"|"link"|"link-dir"|"link-broken"|"special"

---@class core.files.Entry
---@field name string
---@field type "directory"|"file" what opening it does (symlinks count as what they point to)
---@field kind core.files.Kind what it is, for colouring
---@field target? string symlink target as written

--- Children of `dir`, directories first, then by name (case-insensitive).
--- Names with newlines can't be shown and are skipped.
---@param dir string
---@param hidden boolean
---@param light? boolean only `name` and `type` are filled in right: no executable bit, no symlink
---  targets and no broken-link detection (those cost an lstat or readlink per entry)
---@return core.files.Entry[]? list, string? err
function M.list(dir, hidden, light)
  local handle, err = uv.fs_scandir(dir)
  if not handle then
    return nil, err
  end
  local out = {}
  while true do
    local name, t = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if (hidden or name:sub(1, 1) ~= ".") and not name:find("\n", 1, true) then
      local path = vim.fs.joinpath(dir, name)
      local entry = { name = name, type = "file", kind = "file" }
      if t == nil or t == "unknown" then
        local lst = uv.fs_lstat(path)
        t = lst and lst.type or "file"
      end
      if t == "directory" then
        entry.type, entry.kind = "directory", "directory"
      elseif t == "link" and light then
        local st = uv.fs_stat(path)
        if st and st.type == "directory" then
          entry.type, entry.kind = "directory", "link-dir"
        end
      elseif t == "link" then
        entry.target = uv.fs_readlink(path)
        local st = uv.fs_stat(path)
        if not st then
          entry.kind = "link-broken"
        elseif st.type == "directory" then
          entry.type, entry.kind = "directory", "link-dir"
        else
          entry.kind = "link"
        end
      elseif t == "file" then
        local st = not light and uv.fs_lstat(path)
        if st and bit.band(st.mode, 73) ~= 0 then -- any execute bit (0111)
          entry.kind = "executable"
        end
      else
        entry.kind = "special" -- fifo, socket, device
      end
      out[#out + 1] = entry
    end
  end
  table.sort(out, function(a, b)
    if (a.type == "directory") ~= (b.type == "directory") then
      return a.type == "directory"
    end
    return a.name:lower() < b.name:lower()
  end)
  return out
end

---@param path string
---@return boolean? ok, string? err
function M.mkdir_p(path)
  if M.is_dir(path) then
    return true
  end
  local ok, res = pcall(vim.fn.mkdir, path, "p")
  if not ok then
    return nil, tostring(res)
  end
  return true
end

--- Create an empty file or a directory (parents included). Fails if it exists.
---@param path string
---@param is_dir boolean
---@return boolean? ok, string? err
function M.create(path, is_dir)
  if M.exists(path) then
    return nil, "already exists: " .. path
  end
  if is_dir then
    return M.mkdir_p(path)
  end
  local ok, err = M.mkdir_p(vim.fs.dirname(path))
  if not ok then
    return nil, err
  end
  local fd, open_err = uv.fs_open(path, "wx", 420) -- 0644
  if not fd then
    return nil, open_err
  end
  uv.fs_close(fd)
  return true
end

---@param src string
---@param dst string
---@return boolean? ok, string? err
local function copy(src, dst)
  local st = uv.fs_lstat(src)
  if not st then
    return nil, "missing source: " .. src
  end
  if st.type == "directory" then
    local ok, err = uv.fs_mkdir(dst, bit.band(st.mode, 4095))
    if not ok then
      return nil, err
    end
    local handle = uv.fs_scandir(src)
    while handle do
      local name = uv.fs_scandir_next(handle)
      if not name then
        break
      end
      local cok, cerr = copy(vim.fs.joinpath(src, name), vim.fs.joinpath(dst, name))
      if not cok then
        return nil, cerr
      end
    end
    return true
  elseif st.type == "link" then
    local target = uv.fs_readlink(src)
    return uv.fs_symlink(target, dst)
  end
  return uv.fs_copyfile(src, dst, { excl = true })
end

--- Recursive copy; parents of `dst` are created.
---@param src string
---@param dst string
---@return boolean? ok, string? err
function M.copy(src, dst)
  local ok, err = M.mkdir_p(vim.fs.dirname(dst))
  if not ok then
    return nil, err
  end
  return copy(src, dst)
end

--- Recursive delete. Symlinks are unlinked, never followed. A missing path is fine.
---@param path string
---@return boolean? ok, string? err
function M.delete(path)
  local st = uv.fs_lstat(path)
  if not st then
    return true
  end
  if st.type == "directory" then
    local handle = uv.fs_scandir(path)
    while handle do
      local name = uv.fs_scandir_next(handle)
      if not name then
        break
      end
      local ok, err = M.delete(vim.fs.joinpath(path, name))
      if not ok then
        return nil, err
      end
    end
    return uv.fs_rmdir(path)
  end
  return uv.fs_unlink(path)
end

--- Rename, falling back to copy + delete across filesystems. Parents of `dst` are created.
---@param src string
---@param dst string
---@return boolean? ok, string? err
function M.move(src, dst)
  local ok, err = M.mkdir_p(vim.fs.dirname(dst))
  if not ok then
    return nil, err
  end
  local rok, rerr, code = uv.fs_rename(src, dst)
  if rok then
    return true
  end
  if code == "EXDEV" then
    local cok, cerr = copy(src, dst)
    if not cok then
      return nil, cerr
    end
    return M.delete(src)
  end
  return nil, rerr
end

return M
