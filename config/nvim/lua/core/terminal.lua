local config = require("core.config")
local util = require("core.util")

local M = {}

--- One floating terminal per tabpage, keyed by tabpage handle.
---@type table<integer, { buf: integer?, win: integer? }>
local floats = {}

---@return { buf: integer?, win: integer? }
local function tab_float()
  local tab = vim.api.nvim_get_current_tabpage()
  floats[tab] = floats[tab] or {}
  return floats[tab]
end

---@param buf integer
---@return boolean
local function live(buf)
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "terminal" then
    return false
  end
  local job = vim.b[buf].terminal_job_id
  return job ~= nil and vim.fn.jobwait({ job }, 0)[1] == -1
end

--- Windows showing `buf` that are the only window in their tab. Deleting the
--- buffer would close such a window, and with it the tab.
---@param buf integer
---@return integer[]
local function sole_windows(buf)
  local wins = {}
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if #vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win)) == 1 then
      table.insert(wins, win)
    end
  end
  return wins
end

--- Values between 0 and 1 are a fraction of `total`; anything else is an
--- absolute number of lines/columns.
---@param value number
---@param total integer
---@return integer
local function size(value, total)
  if value > 0 and value < 1 then
    return math.max(1, math.floor(total * value))
  end
  return math.max(1, math.floor(value))
end

--- Start the user's shell as a terminal job in the current buffer.
---@param dir? string working directory (nil: Neovim's)
local function start_shell(dir)
  vim.fn.jobstart(vim.o.shell, { term = true, cwd = dir })
end

---@alias core.TermPlacement "full"|"bottom"|"right"|"float"

--- Open a terminal. `full` (the default, see `terminal.default`) takes over the
--- current window; `bottom` and `right` split; `float` toggles the popup.
---@param where core.TermPlacement?
function M.open(where)
  local cfg = config.get().terminal
  where = where or cfg.default
  if where == "float" then
    return M.toggle_float()
  end
  -- From the file browser a new shell starts in the browsed directory.
  local dir = require("core.files").current_dir()
  if where == "right" then
    vim.cmd(("botright vertical %dnew"):format(size(cfg.right_width, vim.o.columns)))
  elseif where == "bottom" then
    local rows = util.area().height
    vim.cmd(("botright %dnew"):format(size(cfg.bottom_height, rows)))
  end
  if dir then
    if where == "full" then
      vim.cmd.enew()
    end
    start_shell(dir)
  else
    vim.cmd.terminal()
  end
end

---@param win integer
---@return boolean
local function plain_window(win)
  return vim.api.nvim_win_get_config(win).relative == ""
    and vim.bo[vim.api.nvim_win_get_buf(win)].buftype == ""
end

--- Where a file requested from inside a terminal should open: the previous
--- window if it holds an ordinary buffer, else any ordinary window of this
--- tab, else a new split above the terminal (a full-window terminal has none).
---@param force_split boolean?
---@return integer
local function edit_window(force_split)
  local cur = vim.api.nvim_get_current_win()
  -- The floating terminal would cover the file: hide it, the shell lives on.
  if vim.api.nvim_win_get_config(cur).relative ~= "" then
    local float = tab_float()
    if float.win == cur then
      vim.api.nvim_win_hide(cur)
      float.win = nil
    end
  end

  if not force_split then
    local prev = vim.fn.win_getid(vim.fn.winnr("#"))
    if prev ~= 0 and vim.api.nvim_win_is_valid(prev) and plain_window(prev) then
      return prev
    end
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if plain_window(win) then
        return win
      end
    end
  end

  vim.cmd("leftabove split")
  return vim.api.nvim_get_current_win()
end

--- Open files requested from a terminal (called over RPC by the `nvim` shim).
---@param paths string[]
---@param opts { line: integer?, wait: boolean? }?
---@return integer? buf  first buffer, for the shim to wait on
function M.edit(paths, opts)
  opts = opts or {}
  local win = edit_window(opts.wait)
  vim.api.nvim_set_current_win(win)

  local first
  for i, path in ipairs(paths) do
    if i == 1 then
      vim.cmd({ cmd = "edit", args = { path } })
      first = vim.api.nvim_get_current_buf()
    else
      vim.cmd({ cmd = "badd", args = { path } })
    end
  end

  if first and opts.line then
    pcall(vim.api.nvim_win_set_cursor, win, { opts.line, 0 })
  end
  if first and opts.wait then
    vim.bo[first].bufhidden = "wipe" -- closing the window ends the wait
  end
  return first
end

--- Put an `nvim` wrapper first on PATH so that running `nvim file` inside a
--- terminal opens the file here (see scripts/term_remote.lua). The wrapper
--- calls this Neovim by absolute path, so it cannot recurse.
local function install_shim()
  local script = vim.api.nvim_get_runtime_file("scripts/term_remote.lua", false)[1]
  if not script then
    return
  end
  local win = vim.fn.has("win32") == 1
  local dir = vim.fs.joinpath(vim.fn.stdpath("data"), "shims")
  vim.fn.mkdir(dir, "p")

  local prog = vim.v.progpath
  local path, body
  if win then
    prog, script = prog:gsub("/", "\\"), script:gsub("/", "\\")
    path = vim.fs.joinpath(dir, "nvim.cmd")
    body = ('@echo off\r\n"%s" -l "%s" %%*\r\nexit /b %%ERRORLEVEL%%\r\n'):format(prog, script)
  else
    path = vim.fs.joinpath(dir, "nvim")
    body = ('#!/bin/sh\nexec "%s" -l "%s" "$@"\n'):format(prog, script)
  end

  local f = io.open(path, "rb")
  local current = f and f:read("*a")
  if f then
    f:close()
  end
  if current ~= body then
    local out = assert(io.open(path, "wb"))
    out:write(body)
    out:close()
    if not win then
      vim.uv.fs_chmod(path, tonumber("755", 8))
    end
  end

  local sep = win and ";" or ":"
  local cur = vim.env.PATH or ""
  local norm = vim.fs.normalize(dir)
  for entry in cur:gmatch("[^" .. sep .. "]+") do
    if vim.fs.normalize(entry) == norm then
      return
    end
  end
  vim.env.PATH = dir .. sep .. cur
end

local function float_config()
  local cfg = config.get().terminal.float
  local area = util.area()
  local width = math.floor(vim.o.columns * cfg.width)
  local height = math.floor(area.height * cfg.height)
  return {
    relative = "editor",
    style = "minimal",
    border = util.border(cfg.border),
    width = width,
    height = height,
    col = math.floor((vim.o.columns - width) / 2),
    row = area.top + math.floor((area.height - height) / 2),
  }
end

---@param float { buf: integer?, win: integer? }
local function float_valid(float)
  return float.win ~= nil and vim.api.nvim_win_is_valid(float.win)
end

--- Toggle the current tab's floating terminal. The shell survives while hidden.
function M.toggle_float()
  local float = tab_float()
  if float_valid(float) then
    vim.api.nvim_win_hide(float.win)
    float.win = nil
    return
  end
  local dir = require("core.files").current_dir()

  if not (float.buf and vim.api.nvim_buf_is_valid(float.buf)) then
    float.buf = vim.api.nvim_create_buf(false, true)
  end
  float.win = vim.api.nvim_open_win(float.buf, true, float_config())
  vim.wo[float.win].winhighlight = "NormalFloat:Normal"

  if vim.bo[float.buf].buftype ~= "terminal" then
    start_shell(dir)
  end
  vim.cmd.startinsert()
end

--- Neovim ships a default TermClose autocmd that runs `:bdelete!` when a plain
--- `:terminal` shell exits cleanly, which closes the window and, for a sole
--- window, the whole tab. Remove it so the handler below is the only one.
local function remove_builtin_term_close()
  local ok, found = pcall(vim.api.nvim_get_autocmds, { event = "TermClose" })
  if not ok then
    return
  end
  for _, ac in ipairs(found) do
    -- Match on the description only: the same group also holds the
    -- "[Process exited]" virtual-text autocmd, which we want to keep.
    local desc = (ac.desc or ""):lower()
    if ac.id and desc:find("close terminal buffer", 1, true) then
      pcall(vim.api.nvim_del_autocmd, ac.id)
    end
  end
end

function M.setup()
  local group = util.augroup("terminal")
  local cfg = config.get().terminal

  remove_builtin_term_close()
  if cfg.remote then
    local ok, err = pcall(install_shim)
    if not ok then
      util.notify("terminal: nvim wrapper not installed: " .. tostring(err), vim.log.levels.WARN)
    end
  end

  vim.api.nvim_create_autocmd("TermOpen", {
    group = group,
    callback = function()
      if cfg.hide_numbers then
        vim.opt_local.number = false
        vim.opt_local.relativenumber = false
        vim.opt_local.signcolumn = "no"
      end
    end,
  })

  if cfg.autoinsert then
    vim.api.nvim_create_autocmd({ "TermOpen", "BufEnter", "WinEnter" }, {
      group = group,
      pattern = "term://*",
      callback = function(ev)
        if live(ev.buf) then
          vim.cmd.startinsert()
        end
      end,
    })
  end

  vim.api.nvim_create_autocmd("TermClose", {
    group = group,
    callback = function(ev)
      local status = vim.v.event.status

      -- An exited terminal is still in Terminal mode, and Neovim closes it on
      -- the next keypress (taking a lone window's tab with it). Drop to Normal
      -- mode first so no keypress can race the cleanup below.
      if #sole_windows(ev.buf) > 0 and vim.api.nvim_get_current_buf() == ev.buf then
        vim.cmd.stopinsert()
      end

      if cfg.close_on_exit and status == 0 then
        vim.schedule(function()
          if not vim.api.nvim_buf_is_valid(ev.buf) then
            return
          end
          -- Deleting the buffer closes its windows, so a window that is alone
          -- in its tab gets an empty buffer first and the tab survives.
          for _, win in ipairs(sole_windows(ev.buf)) do
            vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))
          end
          vim.api.nvim_buf_delete(ev.buf, { force = true })
        end)
      elseif status ~= 0 then
        util.notify(("Terminal exited with status %d"):format(status), vim.log.levels.WARN)
      end
    end,
  })

  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      for _, float in pairs(floats) do
        if float_valid(float) then
          vim.api.nvim_win_set_config(float.win, float_config())
        end
      end
    end,
  })

  -- A closed tab takes its floating terminal with it: wipe the hidden buffer
  -- (which also stops its shell) instead of leaking it.
  vim.api.nvim_create_autocmd("TabClosed", {
    group = group,
    callback = function()
      for tab, float in pairs(floats) do
        if not vim.api.nvim_tabpage_is_valid(tab) then
          floats[tab] = nil
          if float.buf and vim.api.nvim_buf_is_valid(float.buf) then
            pcall(vim.api.nvim_buf_delete, float.buf, { force = true })
          end
        end
      end
    end,
  })

  local placements = { "full", "bottom", "right", "float" }
  vim.api.nvim_create_user_command("Term", function(o)
    if o.args ~= "" and not vim.tbl_contains(placements, o.args) then
      util.notify(("Term: unknown placement %q (%s)"):format(o.args, table.concat(placements, "|")), vim.log.levels.WARN)
      return
    end
    M.open(o.args ~= "" and o.args or nil)
  end, {
    nargs = "?",
    complete = function()
      return placements
    end,
    desc = "Open a terminal (full|bottom|right|float; default: terminal.default)",
  })
end

return M
