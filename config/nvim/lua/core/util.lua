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
  if n > 1 then
    return suffix:format(label, n)
  end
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
  if value ~= nil and value ~= "" then
    return value
  end
  local wb = vim.o.winborder
  if wb == "" then
    return "none"
  end
  if wb:find(",", 1, true) then
    return vim.split(wb, ",", { plain = true }) -- custom 8-character border
  end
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
