-- :checkhealth core
local M = {}

function M.check()
  vim.health.start("core")

  if vim.fn.has("nvim-0.12") == 1 then
    vim.health.ok("Neovim >= 0.12")
  else
    vim.health.error("Neovim >= 0.12 required (autocomplete, pumborder)")
  end
  if vim.o.winborder == "" then
    vim.health.info("'winborder' is empty: floats have no border (set it in lua/user/options.lua)")
  end

  vim.health.start("core.picker tools")
  if vim.fn.executable("rg") == 1 then
    vim.health.ok("rg found (file lists and live grep)")
  else
    vim.health.warn("rg not found: live grep is unavailable and file lists use a slower Lua walk", { "Install ripgrep" })
  end

  vim.health.start("core.completion")
  if vim.fn.exists("&autocomplete") == 1 then
    vim.health.ok(("'autocomplete' %s"):format(vim.o.autocomplete and "on" or "off"))
  else
    vim.health.error("'autocomplete' is missing: this Neovim is too old for the completion setup (needs 0.12+)")
  end
  local copt = vim.opt.completeopt:get()
  for _, need in ipairs({ "menuone", "popup" }) do
    if vim.tbl_contains(copt, need) then
      vim.health.ok("'completeopt' has " .. need)
    else
      vim.health.warn(("'completeopt' lacks '%s' (set in lua/user/options.lua)"):format(need))
    end
  end
  if vim.snippet and vim.snippet.expand then
    vim.health.ok("vim.snippet available")
  else
    vim.health.error("vim.snippet missing; snippet completions cannot be expanded")
  end

  vim.health.start("core.format")
  local format = require("core.format")
  local names = vim.tbl_keys(format.formatters)
  table.sort(names)
  if #names == 0 then
    vim.health.info("no formatters defined (lua/user/format.lua)")
  end
  for _, name in ipairs(names) do
    local cmd = format.formatters[name].cmd
    if vim.fn.executable(cmd) == 1 then
      vim.health.ok(("%s: '%s' found"):format(name, cmd))
    else
      vim.health.info(("%s skipped: '%s' not found in PATH"):format(name, cmd))
    end
  end
  vim.health.info(("format on save: %s"):format(format.enabled() and "on" or "off"))

  vim.health.start("core.treesitter")
  local ts = require("core.treesitter")
  local avail = {} ---@type table<string, { [1]: boolean?, [2]: boolean? }>
  for _, lang in ipairs(require("core.config").get().treesitter.languages) do
    local parser, query = ts.available(lang, true)
    avail[lang] = { parser, query }
    if parser and query then
      vim.health.ok(("%s: parser and highlights query found"):format(lang))
    elseif parser then
      vim.health.warn(("%s: parser found but no queries/%s/highlights.scm; regex syntax stays on"):format(lang, lang))
    else
      vim.health.info(("%s: no parser on 'runtimepath' (parser/%s.so); regex syntax is used"):format(lang, lang))
    end
  end
  vim.health.info(("put extra parsers in %s/site/parser and queries in %s/site/queries/<lang>"):format(vim.fn.stdpath("data"), vim.fn.stdpath("data")))

  vim.health.start("core.picker")
  local pv = require("core.config").get().picker.preview
  if not pv.enabled then
    vim.health.info("preview pane disabled (picker.preview.enabled)")
  else
    vim.health.ok(
      ("preview beside the list from %d columns, above it from %d lines; %d files cached per picker"):format(pv.min_columns, pv.min_lines, pv.cache)
    )
    local tsc = require("core.config").get().treesitter
    if not tsc.enabled then
      vim.health.info("treesitter disabled: previews use regex syntax")
    else
      local with_ts, plain = {}, {}
      for _, lang in ipairs(tsc.languages) do
        local a = avail[lang]
        table.insert(a[1] and a[2] and with_ts or plain, lang)
      end
      if #with_ts > 0 then
        vim.health.ok("previews use treesitter for: " .. table.concat(with_ts, ", "))
      end
      if #plain > 0 then
        vim.health.info("previews use regex syntax for: " .. table.concat(plain, ", ") .. " (no parser + highlights query)")
      end
    end
    if vim.fn.exists("g:syntax_on") == 1 then
      vim.health.ok("syntax is on (regex fallback in previews works)")
    else
      vim.health.warn("syntax is off: files without a treesitter parser are previewed unhighlighted")
    end
    local overrides = vim.tbl_keys(pv.sources or {})
    if #overrides > 0 then
      table.sort(overrides)
      vim.health.info("per-source overrides: " .. table.concat(overrides, ", "))
    end
  end

  vim.health.start("core.indent / core.autopairs")
  local ccfg = require("core.config").get()
  vim.health.info(("indent detection %s; expand pairs %s; indent after openers %s"):format(
    ccfg.indent.detect.enabled and "on" or "off", ccfg.indent.expand_pairs and "on" or "off", ccfg.indent.openers.enabled and "on" or "off"))
  local ap = require("core.autopairs")
  if ccfg.autopairs.enabled and ap.enabled then
    vim.health.ok("auto pairs on")
  else
    vim.health.info("auto pairs off")
  end
  local mapped = vim.fn.maparg("(", "i", false, true)
  if ccfg.autopairs.enabled and (type(mapped) ~= "table" or mapped.expr ~= 1) then
    vim.health.warn("no Insert mode mapping for '(': lua/user/keymaps.lua did not load, so auto pairs are inactive")
  end
  local cr = vim.fn.maparg("<CR>", "i", false, true)
  if type(cr) == "table" and cr.desc and not cr.desc:lower():find("smart newline", 1, true) then
    vim.health.warn("Insert <CR> is mapped elsewhere (" .. cr.desc .. "); smart newline needs the mapping in lua/user/keymaps.lua")
  end

  vim.health.start("core.git")
  if vim.fn.executable("git") == 1 then
    vim.health.ok("git found")
  else
    vim.health.warn("git not found; the statusline git section and blame are off")
  end

  vim.health.start("core.projects")
  vim.health.info("file: " .. require("core.config").get().projects.file)
  vim.health.info(("%d saved project(s)"):format(#require("core.projects").list()))

  vim.health.start("core.typst_preview")
  if vim.fn.executable("tinymist") == 1 then
    vim.health.ok("tinymist found")
  else
    vim.health.info("tinymist not found in PATH; the typst preview is unavailable")
  end

  vim.health.start("core.lsp")
  local lsp = require("core.lsp")
  if #lsp.enabled == 0 then
    vim.health.info("no language servers enabled")
  end
  for _, name in ipairs(lsp.enabled) do
    vim.health.ok(name .. " enabled")
  end
  for name, exe in pairs(lsp.missing) do
    vim.health.info(("%s skipped: '%s' not found in PATH"):format(name, exe))
  end
end

return M
