-- Keymap picker: search every mapping that applies to the current buffer
-- (buffer-local ones included) by key, description or command, plus the custom set
-- from `picker.keymaps.custom`. <C-b> adds / removes Neovim's own built-in commands
-- (read from the help index, doc/index.txt) so the list stays short until asked.
-- <CR> runs a mapping that works in normal mode; others just show their details.
local config = require("core.config")
local matcher = require("core.picker.matcher")
local ui = require("core.picker.ui")
local util = require("core.util")

local M = {}

local QUERY_MODES = { "n", "i", "x", "s", "o", "t", "c" }
-- Display order for the mode letters of one entry.
local DISPLAY_ORDER = { "n", "v", "x", "s", "o", "i", "c", "t" }
-- nvim_get_keymap() reports some mappings under combined mode characters.
local EXPAND = {
  [" "] = { "n", "x", "s", "o" }, -- :map
  ["!"] = { "i", "c" }, -- :map!
  v = { "x", "s" }, -- :vmap
}

-- Section of doc/index.txt -> mode of its rows. A tag prefix (v_aw, o_aw, ...) wins over the section.
local BUILTIN_SECTION = {
  ["insert-index"] = "i",
  ["normal-index"] = "n",
  ["visual-index"] = "x",
  ["ex-edit-index"] = "c",
  ["terminal-mode-index"] = "t",
}
local TAG_MODE = { i = "i", v = "x", c = "c", o = "o", t = "t" }
local GROUP = { buffer = 1, global = 2, custom = 2, builtin = 3 } -- list order

local show_builtin ---@type boolean? kept between opens, like the preview toggle
local builtin_cache ---@type table[]?

---@param s string
---@return string
local function termcodes(s)
  return vim.api.nvim_replace_termcodes(s, true, true, true)
end

--- "CTRL-W +" -> "<C-W>+"; placeholders ({motion}, ["x]) are left as they are.
---@param key string
---@return string
local function bracket_keys(key)
  return (key:gsub("CTRL%-<(%w+)>", "<C-%1>"):gsub("CTRL%-(%S)", "<C-%1>"):gsub("%s+", ""))
end

--- What <CR> can type for a built-in: complete keys, or the part before a {motion} so the
--- command is left waiting for it. nil when the key can't be typed (["x]c, [count]...).
---@param key string
---@return string?
local function typeable(key)
  local base = key:match("^(.-)%s*{[^}]+}") or key
  if base:find("%[[^%]]+%]") then
    return nil
  end
  local keys = bracket_keys(base)
  return keys ~= "" and keys or nil
end

--- Neovim's built-in commands, parsed from the help index once per session.
---@return table[]
local function builtins()
  if builtin_cache then
    return builtin_cache
  end
  local out = {}
  builtin_cache = out
  local file = io.open(vim.env.VIMRUNTIME .. "/doc/index.txt", "r")
  if not file then
    return out
  end
  local mode
  local last ---@type table? the row a wrapped description continues
  for line in file:lines() do
    if line:find("^%d+%.%s") then -- "2. Normal mode   *normal-index*"; "2.1 ..." subsections stay in it
      mode, last = nil, nil
      for tag in line:gmatch("%*([^%s*]+)%*") do
        mode = mode or BUILTIN_SECTION[tag]
      end
    elseif mode then
      local tag, key, desc = line:match("^|([^|]+)|\t+([^\t]+)\t*(.*)$")
      if tag then
        local keys = typeable(key)
        last = {
          lhs = bracket_keys(key),
          lhsraw = termcodes(keys or bracket_keys(key)),
          exec = keys and termcodes(keys) or nil,
          desc = (desc:gsub("^%s*%d?%s+", "")), -- the "2  " before the text is a note reference
          tag = tag,
          source = "builtin",
          modes = { [TAG_MODE[tag:match("^(%a)_")] or mode] = true },
        }
        out[#out + 1] = last
      elseif last and line:find("^\t\t\t\t") then -- wrapped description (the "not used" rows start with two tabs)
        last.desc = (vim.trim(last.desc .. " " .. vim.trim(line)):gsub("^%d%s+", ""))
      else
        last = nil
      end
    end
  end
  file:close()
  return out
end

---@param map table
---@return string
local function describe(map)
  if map.desc and map.desc ~= "" then
    return map.desc
  end
  if map.rhs and map.rhs ~= "" then
    return map.rhs
  end
  if map.callback then
    local info = debug.getinfo(map.callback, "S")
    return ("<lua %s:%d>"):format(vim.fn.fnamemodify(info.short_src, ":t"), info.linedefined)
  end
  return ""
end

--- Show the leader as <leader>. nvim_get_keymap() expands it to the literal
--- leader character (a plain space for the default <Space> leader).
---@param lhs string
---@return string
local function pretty_lhs(lhs)
  local leader = vim.g.mapleader or "\\"
  if leader ~= "" and lhs:sub(1, #leader) == leader then
    return "<leader>" .. lhs:sub(#leader + 1)
  end
  return lhs
end

--- Collapse a set of modes to a short string: "n", "nv", "it", ...
---@param set table<string, boolean>
---@return string
local function mode_string(set)
  local merge = set.x and set.s -- x + s is shown as v
  local out = {}
  for _, m in ipairs(DISPLAY_ORDER) do
    local on = set[m]
    if merge then
      if m == "x" or m == "s" then
        on = false
      elseif m == "v" then
        on = true
      end
    end
    if on then
      out[#out + 1] = m
    end
  end
  return table.concat(out)
end

--- One entry per distinct mapping, with the modes it applies to merged. Built-ins are
--- included only when asked for, and never for a key some mapping already takes over.
---@param with_builtin boolean
---@return table[]
local function collect(with_builtin)
  local entries, index = {}, {}

  ---@param map table
  ---@param buffer boolean
  local function add(map, buffer)
    local lhs = map.lhs
    if lhs:find("^<Plug>") or lhs:find("^<SNR>") then
      return
    end
    local key = table.concat({ buffer and "b" or "g", lhs, map.rhs or "", tostring(map.callback or "") }, "\0")
    local entry = index[key]
    if not entry then
      entry = {
        lhs = lhs,
        lhsraw = map.lhsraw or termcodes(lhs),
        desc = describe(map),
        rhs = map.rhs,
        callback = map.callback,
        buffer = buffer,
        source = buffer and "buffer" or "global",
        modes = {},
      }
      index[key] = entry
      entries[#entries + 1] = entry
    end
    for _, m in ipairs(EXPAND[map.mode] or { map.mode }) do
      entry.modes[m] = true
    end
  end

  for _, mode in ipairs(QUERY_MODES) do
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(0, mode)) do
      add(map, true)
    end
    for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
      add(map, false)
    end
  end

  -- The custom set. It describes a key (mode + lhs) better than the mapping behind it,
  -- so a mapping's modes are dropped where a custom entry covers them.
  local claimed = {}
  local custom = {}
  for _, c in ipairs(config.get().picker.keymaps.custom or {}) do
    if type(c.lhs) == "string" and c.lhs ~= "" then
      local entry = {
        lhs = c.lhs,
        lhsraw = termcodes(c.lhs),
        desc = c.desc or "",
        run = c.run,
        source = "custom",
        modes = {},
      }
      for letter in (c.mode or "n"):gmatch(".") do
        for _, m in ipairs(EXPAND[letter] or { letter }) do
          entry.modes[m] = true
          claimed[m .. "\0" .. entry.lhsraw] = true
        end
      end
      custom[#custom + 1] = entry
    end
  end
  local kept = {}
  for _, entry in ipairs(entries) do
    for m in pairs(entry.modes) do
      if claimed[m .. "\0" .. entry.lhsraw] then
        entry.modes[m] = nil
      end
    end
    if next(entry.modes) then
      kept[#kept + 1] = entry
    end
  end
  entries = vim.list_extend(kept, custom)

  if with_builtin then
    local taken = claimed -- not needed again after this
    for _, entry in ipairs(entries) do
      for m in pairs(entry.modes) do
        taken[m .. "\0" .. entry.lhsraw] = true
      end
    end
    for _, b in ipairs(builtins()) do
      local mode = next(b.modes)
      if not taken[mode .. "\0" .. b.lhsraw] then
        entries[#entries + 1] = b
      end
    end
  end

  -- Buffer-local mappings first, then global and custom, built-ins last; by key within each.
  table.sort(entries, function(a, b)
    if a.source ~= b.source and GROUP[a.source] ~= GROUP[b.source] then
      return GROUP[a.source] < GROUP[b.source]
    end
    return a.lhs < b.lhs
  end)
  return entries
end

local MAX_MARKED = 30 -- lines of a callback marked in the preview

--- A Lua callback shows its definition; anything else shows the mapping's details.
---@param entry table
---@return core.picker.PreviewTarget
local function preview_target(entry)
  local note = entry.mode_text .. "  " .. entry.shown_lhs
  local callback = entry.callback or (type(entry.run) == "function" and entry.run) or nil
  if callback then
    local info = debug.getinfo(callback, "S")
    local path = info and info.source:sub(1, 1) == "@" and info.source:sub(2) or nil
    if path and info.linedefined > 0 and vim.uv.fs_stat(path) then
      local last = info.lastlinedefined > 0 and info.lastlinedefined or info.linedefined
      return {
        kind = "file",
        path = vim.fn.fnamemodify(path, ":p"),
        lnum = info.linedefined,
        end_lnum = math.min(last, info.linedefined + MAX_MARKED - 1),
        note = note,
      }
    end
  end

  local lines = {
    "",
    "  mode    " .. entry.mode_text,
    "  keys    " .. entry.shown_lhs,
    "  scope   " .. (entry.source == "builtin" and "built-in" or entry.source),
  }
  if entry.desc ~= "" then
    lines[#lines + 1] = "  desc    " .. entry.desc
  end
  if entry.tag then
    lines[#lines + 1] = "  help    :help " .. entry.tag
  end
  if entry.rhs and entry.rhs ~= "" then
    lines[#lines + 1] = "  rhs     " .. entry.rhs
  elseif type(entry.run) == "string" then
    lines[#lines + 1] = "  run     " .. entry.run
  elseif callback then
    lines[#lines + 1] = "  rhs     <lua function> (no source available)"
  end
  return { kind = "text", title = "keymap", lines = lines }
end

--- Type an entry's keys as if pressed in the window the picker came from.
---@param entry table
local function run(entry)
  if type(entry.run) == "function" then
    entry.run()
    return
  end
  if type(entry.run) == "string" then
    vim.api.nvim_feedkeys(termcodes(entry.run), "mt", false)
    return
  end
  local keys = entry.source == "builtin" and entry.exec or entry.lhsraw
  if entry.modes.n and keys then
    -- Remap + typed for mappings; built-ins skip the remap so a prefix map can't swallow them.
    vim.api.nvim_feedkeys(keys, entry.source == "builtin" and "nt" or "mt", false)
  else
    util.notify(("%s  %s  ->  %s\n(not a normal-mode mapping, not run)"):format(
      entry.mode_text,
      entry.shown_lhs,
      entry.desc
    ))
  end
end

---@param opts? { builtin?: boolean } set the built-in toggle up front
function M.open(opts)
  local cfg = config.get().picker.keymaps
  if opts and opts.builtin ~= nil then
    show_builtin = opts.builtin
  elseif show_builtin == nil then
    show_builtin = cfg.builtin == true
  end
  local toggle_keys = cfg.toggle or {}

  --- Labels, lookup and matcher for the current state of the toggle.
  ---@return core.Matcher, table<string, table>, integer
  local function build()
    local entries = collect(show_builtin)
    local labels, lookup, seen = {}, {}, {}
    for _, entry in ipairs(entries) do
      entry.mode_text = mode_string(entry.modes)
      entry.shown_lhs = pretty_lhs(entry.lhs)
      local label = ("%-4s %-14s %s%s"):format(
        entry.mode_text,
        entry.shown_lhs,
        entry.desc,
        entry.source == "global" and "" or ("  [%s]"):format(entry.source)
      )
      label = (label:gsub("[\r\n]+", " "):gsub("%s+$", ""))

      label = util.unique_label(seen, label, "%s (%d)")
      labels[#labels + 1] = label
      lookup[label] = entry
    end
    local m = matcher.from_list(labels)
    local key = toggle_keys[1] or "toggle"
    m.hint = show_builtin and (key .. " hides built-ins") or (key .. " shows built-ins")
    return m, lookup, #entries
  end

  -- (A matcher counts 0 until its setup has run, so the emptiness check is on the entries.)
  local current, lookup, total = build()
  if total == 0 then
    util.notify("No keymaps found")
    return
  end

  ui.open({
    title = "Keymaps",
    id = "keymaps",
    matcher = current,
    actions = #toggle_keys > 0 and {
      {
        keys = toggle_keys,
        fn = function(ctl)
          show_builtin = not show_builtin
          local m, l = build()
          lookup = l
          ctl.set_matcher(m)
        end,
      },
    } or nil,
    preview = function(item)
      local entry = lookup[item]
      return entry and preview_target(entry) or nil
    end,
    on_select = function(item)
      local entry = lookup[item]
      if entry then
        run(entry)
      end
    end,
  })
end

return M
