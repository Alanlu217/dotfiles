-- Live grep: the prompt is the search pattern and the list is the matching
-- lines of every file under the root, searched again by ripgrep on each keystroke
-- (the previous search is killed as soon as the query changes).
--
-- Files are chosen by rg itself: it honours .gitignore (inside a repository), skips
-- binary and over-sized files, and uses the same hidden/ignore settings as the file
-- picker. Query syntax: rg's regex with smart case. A leading ' searches the rest as
-- plain text. A pattern that is not valid regex yet (e.g. "foo(" while typing) is
-- searched as plain text too.
--
-- Items are "path:line:col: text"; the picker hands the chosen one back to
-- on_select, which jumps to it.
local config = require("core.config")
local matcher = require("core.picker.matcher")
local ui = require("core.picker.ui")
local util = require("core.util")

local uv = vim.uv

local M = {}

---@param hit { path: string, line: integer, col: integer, text: string }
---@return string
local function label(hit)
  return ("%s:%d:%d: %s"):format(hit.path, hit.line, hit.col, hit.text)
end

---@param item string
---@return string? path, integer? line, integer? col
local function parse_label(item)
  local path, line, col = item:match("^(.-):(%d+):(%d+): ")
  if not path then
    return nil
  end
  return path, tonumber(line), tonumber(col)
end

--- A leading ' means "plain text".
---@param query string
---@param always_fixed boolean
---@return string pattern, boolean fixed
local function parse_query(query, always_fixed)
  if query:sub(1, 1) == "'" then
    return query:sub(2), true
  end
  return query, always_fixed
end

--- Cut `text` to at most `max` bytes without splitting a UTF-8 character.
---@param text string
---@param max integer
---@return string
local function clip(text, max)
  if #text <= max then
    return text
  end
  local start = max + vim.str_utf_start(text, max) -- first byte of the character holding byte `max`
  local cut = (vim.str_utf_end(text, max) == 0) and max or (start - 1)
  return text:sub(1, cut)
end

--- One line of `rg --null --line-number --column`: "path\0line:col:text".
---@param line string
---@param max_text integer
---@return table?
local function parse_hit(line, max_text)
  local nul = line:find("\0", 1, true)
  if not nul then
    return nil
  end
  local path = line:sub(1, nul - 1):gsub("^%./", "")
  local lnum, col, text = line:sub(nul + 1):match("^(%d+):(%d+):(.*)$")
  if not lnum then
    return nil
  end
  text = vim.trim((text:gsub("%c", " ")))
  return { path = path, line = tonumber(lnum), col = tonumber(col), text = clip(text, max_text) }
end

-- Matcher ----------------------------------------------------------------------

local grep_failed = util.notifier("Grep failed")

---@param root string
---@param cfg table config.get().picker
---@return core.Matcher
local function new_matcher(root, cfg)
  local gcfg = cfg.grep
  local m = matcher.new()
  m.loading = false
  local last_count = 0
  local running ---@type { cancel: fun() }?
  local missing_reported = false
  local rg_found = false -- only a positive answer is kept: rg may be installed meanwhile

  -- Everything but the query is fixed for the life of this matcher.
  local base_args = matcher.rg_args({ ignore = cfg.ignore, hidden = cfg.hidden, respect_ignore = cfg.respect_ignore })
  vim.list_extend(base_args, {
    "--line-number",
    "--column",
    "--no-heading",
    "--with-filename",
    "--smart-case",
    "--max-filesize=" .. gcfg.max_filesize,
    "--max-columns=" .. (gcfg.max_text * 2),
    "--max-columns-preview",
  })

  m.count = function()
    return last_count
  end
  --- The query changed while a search runs: stop it, its answer is stale.
  m.cancel = function()
    if running then
      running.cancel()
    end
  end
  local dispose = m.dispose
  m.dispose = function()
    dispose()
    m.cancel()
  end

  ---@param hits table[]
  ---@param more boolean
  ---@param hint string?
  ---@param cb fun(items: string[])
  local function deliver(hits, more, hint, cb)
    local items = {}
    for i, hit in ipairs(hits) do
      items[i] = label(hit)
    end
    last_count = #items
    m.truncated = more
    m.hint = hint
    cb(items)
  end

  --- Run rg for `pattern`. `done(hits, more, status)`: status is "ok", "cancelled", "bad_pattern"
  --- (rg could not parse a regex) or "failed" (stderr text in `err`).
  local function search(pattern, fixed, limit, done)
    local args = vim.list_slice(base_args)
    if fixed then
      args[#args + 1] = "--fixed-strings"
    end
    vim.list_extend(args, { "--regexp", pattern, "--", "." })

    local chunks, lines, killed, cancelled, proc = {}, 0, false, false, nil
    local err = {}
    local mine = {}
    -- The stdout callback runs outside the main loop: it only counts lines (and stops rg once
    -- there are enough); parsing happens in the exit callback.
    local ok, obj = pcall(vim.system, args, {
      cwd = root,
      text = false,
      stdout = function(_, data)
        if data and not killed and not cancelled then
          chunks[#chunks + 1] = data
          lines = lines + select(2, data:gsub("\n", ""))
          if lines > limit and proc then
            killed = true
            proc:kill(15) -- enough hits; stop reading the tree
          end
        end
      end,
      stderr = function(_, data)
        if data then
          err[#err + 1] = data
        end
      end,
    }, vim.schedule_wrap(function(res)
      if running == mine then
        running = nil
      end
      if cancelled then
        return done({}, false, "cancelled")
      end
      local hits, more = {}, false
      for line in table.concat(chunks):gmatch("[^\n]+") do
        local hit = parse_hit(line, gcfg.max_text)
        if hit then
          if #hits >= limit then
            more = true
            break
          end
          hits[#hits + 1] = hit
        end
      end
      if res.code == 2 and #hits == 0 and not killed then
        local text = table.concat(err)
        return done({}, false, text:find("regex parse error", 1, true) and "bad_pattern" or "failed", text)
      end
      done(hits, more, "ok") -- code 1 = no match
    end))
    if not ok then
      return done({}, false, "failed", tostring(obj))
    end
    proc = obj
    mine.cancel = function()
      cancelled = true
      pcall(obj.kill, obj, 15)
    end
    running = mine
  end

  m.filter = function(query, limit, cb)
    local pattern, fixed = parse_query(query, not gcfg.regex)
    if m.disposed or vim.fn.strchars(pattern) < gcfg.min_query then
      last_count, m.truncated, m.hint = 0, false, nil
      cb({})
      return
    end
    rg_found = rg_found or vim.fn.executable("rg") == 1
    if not rg_found then
      if not missing_reported then
        missing_reported = true
        util.notify("Live grep needs ripgrep (rg) on PATH", vim.log.levels.ERROR)
      end
      last_count, m.truncated, m.hint = 0, false, "rg not found"
      cb({})
      return
    end

    search(pattern, fixed, limit, function(hits, more, status, err)
      if status == "bad_pattern" then
        -- Still being typed ("foo("): search it as plain text instead.
        return search(pattern, true, limit, function(h, mo, st, e)
          if st == "failed" then
            grep_failed(tostring(e), vim.log.levels.ERROR)
          end
          deliver(h, mo, "plain text (not a regex)", cb)
        end)
      end
      if status == "failed" then
        grep_failed(tostring(err), vim.log.levels.ERROR)
        last_count, m.truncated, m.hint = 0, false, "search failed"
        cb({})
        return
      end
      -- A cancelled search is partial ({}); the picker discards it for the newer query.
      deliver(hits, more, fixed and "plain text" or nil, cb)
    end)
  end

  return m
end

-- Public -----------------------------------------------------------------------

---@param opts? { root?: string }
function M.open(opts)
  local cfg = config.get().picker
  local root = (opts and opts.root) or uv.cwd()

  local m = new_matcher(root, cfg)
  ui.open({
    title = "Grep",
    id = "grep",
    matcher = m,
    preview = function(item, query)
      local path, line, col = parse_label(item)
      if not path then
        return nil
      end
      local target = { kind = "file", path = vim.fs.joinpath(root, path), lnum = line, col = col }
      -- The whole line is always marked; the match itself too when the query says how long it is.
      local pattern, fixed = parse_query(query, not cfg.grep.regex)
      -- The matcher falls back to plain text for a pattern that is not a regex (yet).
      fixed = fixed or (m.hint ~= nil and m.hint:find("plain text", 1, true) ~= nil)
      if pattern ~= "" then
        target.search = { pattern = pattern, fixed = fixed }
      end
      return target
    end,
    on_select = function(item, action)
      local path, line, col = parse_label(item)
      if not path then
        return
      end
      util.open_file(vim.fs.joinpath(root, path), action)
      local lnum = math.max(1, math.min(line, vim.api.nvim_buf_line_count(0)))
      pcall(vim.api.nvim_win_set_cursor, 0, { lnum, math.max(0, col - 1) })
      vim.cmd.normal({ "zvzz", bang = true })
    end,
  })
end

return M
