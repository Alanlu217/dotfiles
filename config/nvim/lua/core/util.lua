local M = {}

---@param msg string
---@param level? integer
function M.notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "config" })
end

--- A notify function whose messages all start with "<prefix>: ".
---@param prefix string
---@return fun(msg: string, level?: integer)
function M.notifier(prefix)
  return function(msg, level)
    M.notify(prefix .. ": " .. msg, level)
  end
end

--- Run `fn` once `ms` after the last call: (re)starts `timer`, creating it when nil, and
--- returns it so the caller can keep it: `t = util.debounce(t, 100, fn)`.
---@param timer? uv.uv_timer_t
---@param ms integer
---@param fn fun()
---@return uv.uv_timer_t
function M.debounce(timer, ms, fn)
  timer = timer or assert(vim.uv.new_timer())
  timer:stop()
  timer:start(ms, 0, vim.schedule_wrap(fn))
  return timer
end

--- Size of `buf` in bytes.
---@param buf integer
---@return integer
function M.buf_bytes(buf)
  return vim.api.nvim_buf_get_offset(buf, vim.api.nvim_buf_line_count(buf))
end

--- vim.text.diff on Neovim 0.12+, vim.diff before.
M.diff = (vim.text and vim.text.diff) or vim.diff

--- Is `path` somewhere below `under`? (both normalized; not true for `under` itself)
---@param path string
---@param under string
---@return boolean
function M.is_under(path, under)
  return path:sub(1, #under + 1) == under .. "/"
end

--- Is `path` `root` itself or somewhere below it?
---@param path string
---@param root string
---@return boolean
function M.is_within(path, root)
  return path == root or M.is_under(path, root)
end

--- Window highlight and the groups behind it, shared by the picker and the file browser.
M.FLOAT_WINHL = "Normal:PickerNormal,FloatBorder:PickerBorder,FloatTitle:PickerTitle"
M.FLOAT_HL = { PickerNormal = "NormalFloat", PickerBorder = "FloatBorder", PickerTitle = "FloatTitle" }

--- Make `label` unique among those already counted in `seen`: the second occurrence becomes
--- `suffix:format(label, 2)`, e.g. "%s [%d]".
---@param seen table<string, integer>
---@param label string
---@param suffix string
---@return string
function M.unique_label(seen, label, suffix)
  local n = (seen[label] or 0) + 1
  seen[label] = n
  if n > 1 then return suffix:format(label, n) end
  return label
end

--- Ex command that opens a buffer, by picker action.
M.BUFFER_CMDS = { edit = "buffer", split = "sbuffer", vsplit = "vertical sbuffer", tabedit = "tab sbuffer" }

--- Open `path` with an ex command such as "edit", "split" or "tabedit".
---@param path string
---@param action string
function M.open_file(path, action)
  vim.cmd(("%s %s"):format(action, vim.fn.fnameescape(path)))
end

--- Cells a border takes on each side: 0 for none.
---@param border string|string[]
---@return integer
function M.border_edge(border)
  return border == "none" and 0 or 1
end

--- require() that never throws: failures are reported once the UI is up.
---@param mod string
---@return boolean ok, any result
function M.safe_require(mod)
  local ok, res = pcall(require, mod)
  if not ok then
    vim.schedule(function()
      M.notify(("Failed to load '%s':\n%s"):format(mod, res), vim.log.levels.ERROR)
    end)
  end
  return ok, res
end

---@param name string
---@return integer
function M.augroup(name)
  return vim.api.nvim_create_augroup("config_" .. name, { clear = true })
end

---@class core.Flag
---@field global fun(): boolean
---@field enabled fun(buf?: integer): boolean
---@field set fun(value: boolean?, buf?: integer)
---@field toggle fun(buf?: integer): boolean

--- A switch kept in `vim.g[var]` with an override per buffer in `vim.b[buf][var]`; `default()` is
--- the answer while neither is set, `on_change()` runs after every `set`. Buffer 0 is the current one.
---@param var string
---@param default fun(): boolean
---@param on_change? fun()
---@return core.Flag
function M.flag(var, default, on_change)
  local f = {}
  local function resolve(buf)
    return (buf == nil or buf == 0) and vim.api.nvim_get_current_buf() or buf
  end
  function f.global()
    local g = vim.g[var]
    if g == nil then return default() end
    return g ~= false
  end
  function f.enabled(buf)
    local b = vim.b[resolve(buf)][var]
    if b ~= nil then return b ~= false end
    return f.global()
  end
  --- nil clears the override of `buf` (or the global value).
  function f.set(value, buf)
    if buf then
      vim.b[resolve(buf)][var] = value
    else
      vim.g[var] = value
    end
    if on_change then
      on_change()
    end
  end
  --- Flip the value, globally or for `buf`; returns the new state.
  function f.toggle(buf)
    local value
    if buf then
      buf = resolve(buf)
      value = not f.enabled(buf)
    else
      value = not f.global()
    end
    f.set(value, buf)
    return value
  end
  return f
end

--- `:<name> [on|off|toggle|reset]`, with `!` for the current buffer only (`reset` needs it), for a
--- flag. `toggle(buf)`, when given, replaces flipping and reporting (it reports itself).
---@param name string
---@param desc string
---@param label string what the flag is called in messages
---@param flag core.Flag
---@param toggle? fun(buf?: integer)
function M.toggle_command(name, desc, label, flag, toggle)
  local err = M.notifier(name)
  vim.api.nvim_create_user_command(name, function(o)
    local arg = o.args
    if arg ~= "" and arg ~= "on" and arg ~= "off" and arg ~= "toggle" and arg ~= "reset" then
      return err("expected on, off, toggle or reset", vim.log.levels.ERROR)
    end
    if arg == "reset" and not o.bang then
      return err(("reset clears a buffer override, use :%s! reset"):format(name), vim.log.levels.ERROR)
    end
    local buf = o.bang and vim.api.nvim_get_current_buf() or nil
    if arg == "reset" then
      flag.set(nil, buf)
      return M.notify(("%s: buffer override cleared (%s)"):format(label, flag.enabled(buf) and "on" or "off"))
    end
    local value
    if arg == "" or arg == "toggle" then
      if toggle then return toggle(buf) end
      value = flag.toggle(buf)
    else
      value = arg == "on"
      flag.set(value, buf)
    end
    M.notify(("%s (%s): %s"):format(label, buf and "buffer" or "global", value and "on" or "off"))
  end, {
    nargs = "?",
    bang = true,
    complete = function()
      return { "on", "off", "toggle", "reset" }
    end,
    desc = desc,
  })
end

--- Autocmd in `group` running `fn`; `opts` adds pattern, once, buffer and so on.
---@param group integer
---@param events string|string[]
---@param fn fun(ev: table): boolean?
---@param opts? vim.api.keyset.create_autocmd
function M.on(group, events, fn, opts)
  vim.api.nvim_create_autocmd(events, vim.tbl_extend("force", { group = group, callback = fn }, opts or {}))
end

--- Recursive merge; lists and scalars from `over` replace those in `base`.
---@param base table
---@param over table
---@return table
function M.deep_merge(base, over)
  local out = vim.deepcopy(base)
  for k, v in pairs(over) do
    if type(v) == "table" and type(out[k]) == "table" and not vim.islist(v) then
      out[k] = M.deep_merge(out[k], v)
    else
      out[k] = vim.deepcopy(v)
    end
  end
  return out
end

--- Border style for a floating window: `value` when the caller configured one, else
--- the global 'winborder' (so one option styles every float). Always a value
--- nvim_open_win accepts.
---@param value? string|string[]
---@return string|string[]
function M.border(value)
  if value ~= nil and value ~= "" then return value end
  local wb = vim.o.winborder
  if wb == "" then return "none" end
  if wb:find(",", 1, true) then return vim.split(wb, ",", { plain = true }) end -- custom 8-character border
  return wb
end

--- The rows the editor windows occupy, as screen rows for `relative = "editor"`:
--- `top` is the first row below the tabline, `bottom` the row after the last window
--- row (the statusline of the bottom windows included, the command line excluded).
---@return { top: integer, bottom: integer, height: integer }
function M.area()
  local top = 0
  if vim.o.showtabline == 2 or (vim.o.showtabline == 1 and #vim.api.nvim_list_tabpages() > 1) then
    top = 1
  end
  local bottom = vim.o.lines - vim.o.cmdheight
  return { top = top, bottom = bottom, height = bottom - top }
end

--- Rows from the top of the editor to the last row of text, i.e. `area().bottom` minus
--- the statusline row that belongs to the bottom windows.
---@return integer
function M.text_bottom()
  local ls = vim.o.laststatus
  local wins = 0
  if ls == 1 then
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_get_config(w).relative == "" then
        wins = wins + 1
      end
    end
  end
  local has_status = ls >= 2 or (ls == 1 and wins > 1)
  return M.area().bottom - (has_status and 1 or 0)
end

return M
