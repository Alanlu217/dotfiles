-- Editable file browser (oil.nvim style). One buffer per directory, one entry per line;
-- edit the text, then :w to apply: rename = edit a name, delete = delete the line,
-- create = new line (trailing "/" for a directory), copy = yank + paste a line,
-- move = delete here and paste in another browser buffer. Everything is planned,
-- shown and confirmed before anything touches the disk (see core.files.plan).
--
--   :Files [dir]      open the browser (default: the current file's directory)
--
-- Keys inside the browser live in config.files.keys; the global ones (<leader>e /
-- <leader>E) are in lua/user/keymaps.lua. The usual <leader> keys work from here on the
-- browsed directory: <leader>f / <leader>g (picker), <leader>x / <leader>X (terminal), <leader>oa. A live preview of the entry under the cursor
-- floats on the right (it reuses the picker's previewer).
local config = require("core.config")
local fs = require("core.files.fs")
local plan = require("core.files.plan")
local util = require("core.util")

local M = {}

local SCHEME = "files://"
local NS = vim.api.nvim_create_namespace("core.files")
local NS_DIFF = vim.api.nvim_create_namespace("core.files.diff")
local WINHL = util.FLOAT_WINHL

local bufs = {} ---@type table<integer, { dir: string, ids: integer[] }>
local wins = {} ---@type table<integer, { saved: table, pv?: table, gen: integer }>
local hidden ---@type boolean? runtime toggle of dotfiles, initialised from config
local preview_off = false -- the user turned the preview off (kept for the session)
local update_preview ---@type fun(win: integer, now?: boolean) defined with the preview code below

---@return table
local function cfg()
  return config.get().files
end

local notify = util.notifier("Files")

---@param path string
---@return string
local function normalize(path)
  local full = vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
  return (full:gsub("(.)/+$", "%1"))
end

-- Buffers ---------------------------------------------------------------------

---@param buf integer
---@param lnum integer
---@return core.files.Registered?
local function entry_at(buf, lnum)
  local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1]
  local id = line and line:match("^/(%d+) ")
  return id and plan.get(tonumber(id)) or nil
end

---@param win? integer
---@return core.files.Registered?
local function entry_under_cursor(win)
  win = win or vim.api.nvim_get_current_win()
  return entry_at(vim.api.nvim_win_get_buf(win), vim.api.nvim_win_get_cursor(win)[1])
end

--- Name on a line without the id prefix and the directory slash.
---@param line string
---@return string
local function line_name(line)
  local _, name = plan.parse(line)
  return (name:gsub("/+$", ""))
end

---@param buf integer
---@param name string
---@return integer?
local function find_line(buf, name)
  for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if line_name(line) == name then
      return i
    end
  end
end

--- Fill a browser buffer from the disk, dropping unsaved edits.
---@param buf integer
---@param cursor? string entry to put the cursor on in windows showing the buffer
local function render(buf, cursor)
  local st = bufs[buf]
  if not st then
    return
  end
  local list, err = fs.list(st.dir, hidden)
  if not list then
    notify(("cannot read %s: %s"):format(st.dir, err), vim.log.levels.ERROR)
    list = {}
  end

  local lines, ids = {}, {}
  for i, e in ipairs(list) do
    local id = plan.register(st.dir, e)
    ids[i] = id
    lines[i] = ("/%d %s%s"):format(id, e.name, e.type == "directory" and "/" or "")
  end
  st.ids = ids

  -- Remember what each window was on, to put the cursor back by name.
  local keep = {}
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local line = vim.api.nvim_buf_get_lines(buf, vim.api.nvim_win_get_cursor(win)[1] - 1, vim.api.nvim_win_get_cursor(win)[1], false)[1]
    keep[win] = { name = line and line_name(line), lnum = vim.api.nvim_win_get_cursor(win)[1] }
  end

  local levels = vim.bo[buf].undolevels
  vim.bo[buf].undolevels = -1 -- `u` must not walk back into an empty buffer
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modified = false
  vim.bo[buf].undolevels = levels

  M.colorize(buf)
  M.diff_marks()

  for win, k in pairs(keep) do
    if vim.api.nvim_win_is_valid(win) then
      local target = (cursor and find_line(buf, cursor)) or (k.name and find_line(buf, k.name)) or k.lnum
      target = math.max(1, math.min(target, vim.api.nvim_buf_line_count(buf)))
      pcall(vim.api.nvim_win_set_cursor, win, { target, 0 })
      update_preview(win)
    end
  end
end

local KIND_HL = {
  directory = "FilesDirectory",
  file = "FilesFile",
  executable = "FilesExecutable",
  link = "FilesLink",
  ["link-dir"] = "FilesLinkDir",
  ["link-broken"] = "FilesLinkBroken",
  special = "FilesSpecial",
}

local function define_highlights()
  local links = {
    FilesDirectory = "Directory",
    FilesFile = "Normal",
    FilesExecutable = "String",
    FilesLink = "Special",
    FilesLinkBroken = "DiagnosticError",
    FilesSpecial = "WarningMsg",
    FilesTarget = "Comment",
  }
  for name, link in pairs(vim.tbl_extend("error", links, util.FLOAT_HL)) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
  -- Line-number colours for pending edits: the same groups as core.gitsigns. When git signs are not
  -- active (no repo, or loaded later) they are defined here; `default` lets gitsigns override them.
  local fallback = {
    CoreGitSignAdd = { "Added", "#98c379" },
    CoreGitSignChange = { "Changed", "#e5c07b" },
    CoreGitSignDelete = { "Removed", "#e06c75" },
  }
  for name, f in pairs(fallback) do
    local from = vim.api.nvim_get_hl(0, { name = f[1], link = false })
    vim.api.nvim_set_hl(0, name, { fg = from.fg or f[2], default = true })
  end
  -- A link to a directory: the link colour, bold.
  local special = vim.api.nvim_get_hl(0, { name = "Special", link = false })
  vim.api.nvim_set_hl(0, "FilesLinkDir", vim.tbl_extend("force", special, { bold = true, default = true }))
end

--- Colour the names by kind; symlink targets are shown as virtual text, not as text.
---@param buf integer
function M.colorize(buf)
  vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  if not cfg().colors then
    return
  end
  for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    local id, name = plan.parse(line)
    if name ~= "" then
      local e = id and plan.get(id)
      local kind = e and e.kind or (name:sub(-1) == "/" and "directory" or "file")
      local col = #line - #name
      if not id then
        col = #line - #line:gsub("^%s+", "")
      end
      vim.api.nvim_buf_set_extmark(buf, NS, i - 1, col, {
        end_col = #line,
        hl_group = KIND_HL[kind] or "FilesFile",
        priority = 100,
      })
      if e and e.target then
        vim.api.nvim_buf_set_extmark(buf, NS, i - 1, 0, {
          virt_text = { { " -> " .. e.target, "FilesTarget" } },
          virt_text_pos = "eol",
          hl_mode = "combine",
        })
      end
    end
  end
end

--- Colour the line numbers of every browser buffer by what :w would do with the line, like git
--- signs: new line / extra copy = add, renamed or moved in = change; a gap where an entry was
--- deleted (or moved out) = delete, on the line that took its place. Compares against the ids
--- rendered for each buffer, so it matches plan.build.
function M.diff_marks()
  local list = {}
  for buf in pairs(bufs) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, NS_DIFF, 0, -1)
      list[#list + 1] = buf
    end
  end
  if not cfg().diff_numbers then
    return
  end
  table.sort(list)

  -- Where every id appears: in buffer order, then line order (the order plan.build uses).
  local lines_of, seen = {}, {} ---@type table<integer, string[]>, table<integer, { buf: integer, lnum: integer, dst: string }[]>
  for _, buf in ipairs(list) do
    lines_of[buf] = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    for lnum, line in ipairs(lines_of[buf]) do
      local id, name = plan.parse(line)
      if id and plan.get(id) and name ~= "" then
        name = name:gsub("/+$", "")
        seen[id] = seen[id] or {}
        table.insert(seen[id], { buf = buf, lnum = lnum, dst = vim.fs.normalize(vim.fs.joinpath(bufs[buf].dir, name)) })
      end
    end
  end

  -- Per id one occurrence stays or moves (the one still at its path, else the first); the rest are copies.
  local kind = {} ---@type table<integer, table<integer, "add"|"change">>
  for _, buf in ipairs(list) do
    kind[buf] = {}
  end
  for id, occ in pairs(seen) do
    local path = plan.get(id).path
    local primary = 1
    for i, o in ipairs(occ) do
      if o.dst == path then
        primary = i
        break
      end
    end
    for i, o in ipairs(occ) do
      if i ~= primary then
        kind[o.buf][o.lnum] = "add"
      elseif o.dst ~= path then
        kind[o.buf][o.lnum] = "change"
      end
    end
  end

  for _, buf in ipairs(list) do
    local marks, lines = kind[buf], lines_of[buf]
    local first = {} ---@type table<integer, integer> id -> first line in this buffer
    for lnum, line in ipairs(lines) do
      local id, name = plan.parse(line)
      if name ~= "" then
        if not (id and plan.get(id)) then
          marks[lnum] = "add"
        elseif not first[id] then
          first[id] = lnum
        end
      end
    end
    -- Entries rendered here that no line carries any more.
    local prev = 0 -- line of the nearest surviving entry above
    for _, id in ipairs(bufs[buf].ids) do
      if first[id] then
        prev = first[id]
      elseif plan.get(id) then
        local at = math.min(prev + 1, #lines)
        if not marks[at] then
          marks[at] = "delete"
        end
      end
    end
    for lnum, k in pairs(marks) do
      vim.api.nvim_buf_set_extmark(buf, NS_DIFF, lnum - 1, 0, {
        number_hl_group = "CoreGitSign" .. k:sub(1, 1):upper() .. k:sub(2),
        priority = 100,
      })
    end
  end
end

---@param buf integer
local function set_syntax(buf)
  vim.api.nvim_buf_call(buf, function()
    vim.cmd([[syntax match FilesId /^\/\d\+ / conceal]])
    if not cfg().colors then
      vim.cmd([[syntax match FilesDirectory /^\/\d\+ \zs.*\/$/]])
    end
  end)
end

-- Windows: options, winbar, preview ---------------------------------------------------

---@param dir string
---@return string
local function winbar_text(dir)
  local text = " " .. vim.fn.fnamemodify(dir, ":~")
  if normalize(vim.uv.cwd() or "") == dir then
    text = text .. "  (cwd)"
  end
  return (text:gsub("%%", "%%%%"))
end

local preview_cfg_cache ---@type { base: table, over: table, value: table }?

--- The picker's preview settings with this browser's overrides; rebuilt only when either changes.
---@return table
local function preview_cfg()
  local base, over = config.get().picker.preview, cfg().preview
  local hit = preview_cfg_cache
  if not hit or hit.base ~= base or hit.over ~= over then
    hit = { base = base, over = over, value = vim.tbl_extend("force", base, over) }
    preview_cfg_cache = hit
  end
  return hit.value
end

---@param win integer
---@return table?
local function preview_layout(win)
  local pcfg = preview_cfg()
  local width, height = vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win)
  if pcfg.enabled == false or preview_off or width < pcfg.min_columns then
    return nil
  end
  local border = util.border(pcfg.border)
  local edge = util.border_edge(border)
  local outer = math.max(20, math.floor(width * pcfg.width))
  return {
    relative = "win",
    win = win,
    style = "minimal",
    border = border,
    focusable = false,
    row = 0,
    col = width - outer,
    width = math.max(1, outer - 2 * edge),
    height = math.max(1, height - 2 * edge),
  }
end

---@param e core.files.Registered
---@return core.picker.PreviewTarget
local function target_for(e)
  if e.type == "directory" then
    local list = fs.list(e.path, hidden, true) or {}
    local lines = {}
    for i, item in ipairs(list) do
      if i > 500 then
        lines[#lines + 1] = "..."
        break
      end
      lines[#lines + 1] = item.name .. (item.type == "directory" and "/" or "")
    end
    if #lines == 0 then
      lines = { "(empty)" }
    end
    return { kind = "text", title = vim.fn.fnamemodify(e.path, ":~") .. "/", lines = lines }
  end
  return { kind = "file", path = e.path }
end

---@param win integer
---@param now? boolean skip the debounce
function update_preview(win, now)
  local st = wins[win]
  if not st or not st.pv then
    return
  end
  st.gen = st.gen + 1
  local gen = st.gen
  local function run()
    if wins[win] ~= st or st.gen ~= gen or not st.pv or not vim.api.nvim_win_is_valid(win) then
      return
    end
    local e = entry_under_cursor(win)
    st.pv.show(e and target_for(e) or nil)
  end
  if now then
    run()
  else
    st.timer = util.debounce(st.timer, preview_cfg().debounce or 40, run)
  end
end

--- Make the preview of `win` match what is wanted (on/off, size).
---@param win integer
local function sync_preview(win)
  local st = wins[win]
  if not st then
    return
  end
  local layout = preview_layout(win)
  if not layout then
    if st.pv then
      st.pv.dispose()
      st.pv = nil
    end
    return
  end
  if not st.pv then
    st.pv = require("core.picker.preview").new({ cfg = preview_cfg(), winhl = WINHL })
  end
  st.pv.set_layout(layout)
  update_preview(win, true)
end

local WIN_OPTS = {
  conceallevel = 3,
  concealcursor = "nvic",
  cursorline = true,
  wrap = false,
  list = false,
  spell = false,
  foldenable = false,
}

---@param win integer
local function refresh_winbar(win)
  local st = wins[win]
  if st and vim.api.nvim_win_is_valid(win) then
    local b = bufs[vim.api.nvim_win_get_buf(win)]
    if b then
      vim.api.nvim_set_option_value("winbar", winbar_text(b.dir), { scope = "local", win = win })
    end
  end
end

---@param win integer
local function attach(win)
  if wins[win] then
    refresh_winbar(win)
    sync_preview(win)
    return
  end
  local st = { saved = {}, gen = 0 }
  wins[win] = st
  for k, v in pairs(WIN_OPTS) do
    st.saved[k] = vim.api.nvim_get_option_value(k, { scope = "local", win = win })
    vim.api.nvim_set_option_value(k, v, { scope = "local", win = win })
  end
  st.saved.winbar = vim.api.nvim_get_option_value("winbar", { scope = "local", win = win })
  refresh_winbar(win)
  sync_preview(win)
end

---@param win integer
local function detach(win)
  local st = wins[win]
  if not st then
    return
  end
  wins[win] = nil
  if st.timer then
    st.timer:stop()
    st.timer:close()
    st.timer = nil
  end
  if st.pv then
    st.pv.dispose()
  end
  if vim.api.nvim_win_is_valid(win) then
    for k, v in pairs(st.saved) do
      pcall(vim.api.nvim_set_option_value, k, v, { scope = "local", win = win })
    end
  end
end

-- Applying edits ----------------------------------------------------------------------

---@param src string
---@param dst string
local function follow_move(src, dst)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) and vim.bo[b].buftype == "" then
      local name = vim.api.nvim_buf_get_name(b)
      if util.is_within(name, src) then
        pcall(vim.api.nvim_buf_set_name, b, dst .. name:sub(#src + 1))
      end
    end
  end
end

---@param path string
local function drop_deleted(path)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) and vim.bo[b].buftype == "" and not vim.bo[b].modified then
      local name = vim.api.nvim_buf_get_name(b)
      if util.is_within(name, path) then
        pcall(vim.api.nvim_buf_delete, b, { force = true })
      end
    end
  end
end

local function refresh_all()
  for buf, st in pairs(bufs) do
    if not vim.api.nvim_buf_is_valid(buf) then
      bufs[buf] = nil
    elseif fs.is_dir(st.dir) then
      render(buf)
    else
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
      bufs[buf] = nil
    end
  end
end

--- :w in any browser buffer applies the edits of all modified browser buffers together.
function M.save()
  local list = {}
  for buf, st in pairs(bufs) do
    if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].modified then
      list[#list + 1] = { dir = st.dir, ids = st.ids, lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false) }
    end
  end
  local p, err = plan.build(list)
  if not p then
    notify(err or "invalid edit", vim.log.levels.ERROR)
    return
  end
  if plan.is_empty(p) then
    for buf in pairs(bufs) do
      if vim.api.nvim_buf_is_valid(buf) then
        vim.bo[buf].modified = false
      end
    end
    notify("no changes")
    return
  end

  if cfg().confirm and not plan.only_creates(p) then
    local lines = plan.describe(p)
    if #lines > 25 then
      local extra = #lines - 25
      lines = vim.list_slice(lines, 1, 25)
      lines[#lines + 1] = ("... and %d more"):format(extra)
    end
    local choice = vim.fn.confirm(table.concat(lines, "\n"), "&Apply\n&Cancel", 2, "Question")
    if choice ~= 1 then
      return
    end
  end

  local done, run_err = plan.execute(p, { on_move = follow_move, on_delete = drop_deleted })
  refresh_all()
  if run_err then
    notify(run_err, vim.log.levels.ERROR)
  else
    notify(("%d change(s) applied"):format(done))
  end
end

-- Opening -------------------------------------------------------------------------------

local KEY_DOC = {} -- filled by setup_keys, shown by g?

---@param buf integer
---@param keys? string[]
---@param fn fun()
---@param desc string
local function map(buf, keys, fn, desc)
  for _, lhs in ipairs(keys or {}) do
    vim.keymap.set("n", lhs, fn, { buffer = buf, desc = "Files: " .. desc })
    KEY_DOC[#KEY_DOC + 1] = ("%-8s %s"):format(lhs, desc)
  end
end

---@param action "edit"|"split"|"vsplit"|"tabedit"
local function open_entry(action)
  local e = entry_under_cursor()
  if not e then
    notify("nothing to open here (save new entries first)", vim.log.levels.WARN)
    return
  end
  if e.type == "directory" then
    M.open(e.path, { action = action })
  else
    vim.cmd(("%s %s"):format(action, vim.fn.fnameescape(e.path)))
  end
end

---@param scope "lcd"|"tcd"|"cd"
---@param dir string
local function change_dir(scope, dir)
  local ok, err = pcall(vim.cmd, ("%s %s"):format(scope, vim.fn.fnameescape(dir)))
  if not ok then
    notify(("%s failed: %s"):format(scope, err), vim.log.levels.ERROR)
    return
  end
  notify(("%s %s"):format(scope, vim.fn.fnamemodify(dir, ":~")))
  for win in pairs(wins) do
    refresh_winbar(win)
  end
end

local function toggle_hidden()
  hidden = not hidden
  for buf in pairs(bufs) do
    if vim.api.nvim_buf_is_valid(buf) then
      if vim.bo[buf].modified then
        notify("kept the old listing of a buffer with unsaved edits", vim.log.levels.WARN)
      else
        render(buf)
      end
    end
  end
  notify(hidden and "showing hidden files" or "hiding hidden files")
end

local function toggle_preview()
  preview_off = not preview_off
  for win in pairs(wins) do
    sync_preview(win)
  end
end

local function show_help()
  local lines = vim.list_extend({ " Files", "" }, vim.tbl_map(function(l) return " " .. l end, KEY_DOC))
  lines[#lines + 1] = ""
  lines[#lines + 1] = " Edit names, delete/add/yank/paste lines, then :w to apply."
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  local width = 0
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    style = "minimal",
    border = util.border(),
    width = width + 2,
    height = #lines,
    row = math.max(0, math.floor((vim.o.lines - #lines) / 2)),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
  })
  vim.wo[win].winhighlight = WINHL
  for _, key in ipairs({ "q", "<Esc>", "<CR>", "g?" }) do
    vim.keymap.set("n", key, function()
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
      end
    end, { buffer = buf, nowait = true })
  end
end

---@param buf integer
local function setup_keys(buf)
  local k = cfg().keys
  local function here()
    return bufs[buf] and bufs[buf].dir
  end
  KEY_DOC = {}
  map(buf, k.open, function() open_entry("edit") end, "open")
  map(buf, k.split, function() open_entry("split") end, "open in split")
  map(buf, k.vsplit, function() open_entry("vsplit") end, "open in vsplit")
  map(buf, k.tab, function() open_entry("tabedit") end, "open in tab")
  map(buf, k.parent, function()
    local dir = here()
    if dir and dir ~= "/" then
      M.open(vim.fs.dirname(dir), { cursor = vim.fs.basename(dir) })
    end
  end, "parent directory")
  map(buf, k.lcd, function() change_dir("lcd", here()) end, ":lcd to this directory (window)")
  map(buf, k.tcd, function() change_dir("tcd", here()) end, ":tcd to this directory (tab)")
  map(buf, k.cd, function() change_dir("cd", here()) end, ":cd to this directory (global)")
  map(buf, k.hidden, toggle_hidden, "toggle hidden files")
  map(buf, k.refresh, function()
    if vim.bo[buf].modified then
      notify("unsaved edits (:e! discards them)", vim.log.levels.WARN)
    else
      render(buf)
    end
    vim.cmd.redraw()
  end, "refresh")
  map(buf, k.preview_toggle, toggle_preview, "toggle preview")
  map(buf, k.preview_down, function()
    local st = wins[vim.api.nvim_get_current_win()]
    if st and st.pv then st.pv.page(1) end
  end, "preview page down")
  map(buf, k.preview_up, function()
    local st = wins[vim.api.nvim_get_current_win()]
    if st and st.pv then st.pv.page(-1) end
  end, "preview page up")
  -- The preview float can't be focused, so the wheel is routed by pointer position.
  for dir, key in pairs({ up = "<ScrollWheelUp>", down = "<ScrollWheelDown>", left = "<ScrollWheelLeft>", right = "<ScrollWheelRight>" }) do
    vim.keymap.set({ "n", "i" }, key, function()
      local st = wins[vim.api.nvim_get_current_win()]
      local pos = vim.fn.getmousepos()
      if st and st.pv and st.pv.contains(pos.screenrow, pos.screencol) then
        st.pv.wheel(dir)
      else
        vim.api.nvim_feedkeys(vim.keycode(key), "n", false)
      end
    end, { buffer = buf, silent = true, desc = "files: wheel over the preview scrolls it" })
  end
  map(buf, k.yank_path, function()
    local e = entry_under_cursor()
    local path = e and e.path or here()
    vim.fn.setreg('"', path)
    pcall(vim.fn.setreg, "+", path)
    notify("yanked " .. vim.fn.fnamemodify(path, ":~"))
  end, "yank full path")
  map(buf, k.system_open, function()
    local e = entry_under_cursor()
    vim.ui.open(e and e.path or here())
  end, "open with the system opener")
  map(buf, k.help, show_help, "this help")
end

---@param dir string normalized
---@return integer
local function get_buf(dir)
  for buf, st in pairs(bufs) do
    if st.dir == dir and vim.api.nvim_buf_is_valid(buf) then
      return buf
    end
  end
  local buf = vim.api.nvim_create_buf(false, false)
  bufs[buf] = { dir = dir, ids = {} }
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "files"
  vim.api.nvim_buf_set_name(buf, SCHEME .. dir)
  set_syntax(buf)
  setup_keys(buf)
  return buf
end

---@param buf integer
---@return boolean
local function is_dir_buffer(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  return name ~= "" and not bufs[buf] and vim.bo[buf].buftype == "" and vim.fn.isdirectory(name) == 1
end

--- Open the browser on `dir`.
---@param dir string
---@param opts? { cursor?: string, action?: "edit"|"split"|"vsplit"|"tabedit" } `cursor`: entry to put the cursor on
function M.open(dir, opts)
  opts = opts or {}
  dir = normalize(dir)
  if not fs.is_dir(dir) then
    notify("not a directory: " .. dir, vim.log.levels.ERROR)
    return
  end
  if hidden == nil then
    hidden = cfg().hidden
  end

  local old = vim.api.nvim_get_current_buf()
  local buf = get_buf(dir)
  if opts.action and opts.action ~= "edit" then
    vim.cmd(opts.action)
  end
  vim.api.nvim_set_current_buf(buf)
  if not vim.bo[buf].modified then
    render(buf, opts.cursor)
  elseif opts.cursor then
    local lnum = find_line(buf, opts.cursor)
    if lnum then
      pcall(vim.api.nvim_win_set_cursor, 0, { lnum, 0 })
    end
  end
  if old ~= buf and is_dir_buffer(old) then
    pcall(vim.api.nvim_buf_delete, old, { force = true })
  end
  attach(vim.api.nvim_get_current_win())
end

--- The directory shown by the browser in the current window, or nil outside one. The
--- picker, terminals and project saving use it as their default directory.
---@return string?
function M.current_dir()
  local st = bufs[vim.api.nvim_get_current_buf()]
  return st and st.dir or nil
end

--- Browse the directory of the current file (cursor on the file); in a browser, reopen it.
function M.here()
  local st = bufs[vim.api.nvim_get_current_buf()]
  if st then
    return M.open(st.dir)
  end
  local name = vim.api.nvim_buf_get_name(0)
  if vim.bo.buftype == "" and name ~= "" then
    return M.open(vim.fs.dirname(name), { cursor = vim.fs.basename(name) })
  end
  M.cwd()
end

--- Browse the working directory (:lcd / :tcd / :cd aware).
function M.cwd()
  M.open(vim.uv.cwd() or ".")
end

local stale = {} ---@type table<integer, true> browser buffers edited since their marks were drawn
local refresh_timer ---@type uv.uv_timer_t?

function M.setup()
  define_highlights()
  local group = util.augroup("files")

  if cfg().hijack_netrw then
    vim.g.loaded_netrw = 1
    vim.g.loaded_netrwPlugin = 1
    vim.api.nvim_create_autocmd("BufEnter", {
      group = group,
      desc = "Browse directories with the file browser",
      callback = function(a)
        if is_dir_buffer(a.buf) then
          vim.schedule(function()
            if vim.api.nvim_buf_is_valid(a.buf) and vim.api.nvim_get_current_buf() == a.buf then
              M.open(vim.api.nvim_buf_get_name(a.buf))
            end
          end)
        end
      end,
    })
  end

  vim.api.nvim_create_autocmd("BufWriteCmd", {
    group = group,
    pattern = SCHEME .. "*",
    callback = function()
      M.save()
    end,
  })
  vim.api.nvim_create_autocmd("BufReadCmd", {
    group = group,
    pattern = SCHEME .. "*",
    callback = function(a)
      render(a.buf) -- :e! discards the edits
    end,
  })
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function(a)
      if bufs[a.buf] then
        attach(vim.api.nvim_get_current_win())
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWinLeave", {
    group = group,
    callback = function(a)
      if bufs[a.buf] then
        detach(vim.api.nvim_get_current_win())
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(a)
      detach(tonumber(a.match))
    end,
  })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group,
    callback = function(a)
      if bufs[a.buf] then
        update_preview(vim.api.nvim_get_current_win())
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "VimResized", "WinResized" }, {
    group = group,
    callback = function()
      for win in pairs(wins) do
        if vim.api.nvim_win_is_valid(win) then
          sync_preview(win)
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = group,
    callback = function(a)
      if not bufs[a.buf] then
        return
      end
      -- Redone once typing pauses; every keystroke would rebuild all marks of the buffer.
      stale[a.buf] = true
      refresh_timer = util.debounce(refresh_timer, 30, function()
        local list = stale
        stale = {}
        for buf in pairs(list) do
          if bufs[buf] and vim.api.nvim_buf_is_valid(buf) then
            M.colorize(buf)
          end
        end
        M.diff_marks()
      end)
    end,
  })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = define_highlights,
  })
  vim.api.nvim_create_autocmd("DirChanged", {
    group = group,
    callback = function()
      for win in pairs(wins) do
        refresh_winbar(win)
      end
    end,
  })

  vim.api.nvim_create_user_command("Files", function(o)
    if o.args ~= "" then
      M.open(o.args)
    else
      M.here()
    end
  end, { nargs = "?", complete = "dir", desc = "File browser (default: directory of the current file)" })
end

return M
