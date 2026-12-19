-- Thin layer over Neovim's built-in LSP client (vim.lsp.config / vim.lsp.enable).
-- Mechanism only: which servers to run and which keys to bind live in lua/user/lsp.lua.
--
-- Neovim >= 0.11 already binds: K (hover), grn (rename), gra (code action),
-- grr (references), gri (implementation), gO (symbols), [d / ]d (diagnostics),
-- and <C-s> in insert mode (signature help).
local config = require("core.config")
local util = require("core.util")

local M = {}

---@type string[] servers that were enabled
M.enabled = {}
---@type table<string, string> servers skipped because their binary is missing (name -> executable)
M.missing = {}

local attach_handlers = {} ---@type (fun(client: vim.lsp.Client, buf: integer))[]

--- Pick the workspace root for a buffer.
---
--- Never use $HOME or / as a project root. A stray ~/.git (a dotfiles repo) would
--- otherwise make a server index the whole home directory.
---
--- When no usable marker is found the server still starts, so a loose file works
--- ("single file mode"): the root falls back to the file's own directory, or to no
--- root at all when that directory is $HOME or /. Set `single_file = false` on a
--- server's config to require a real project instead.
---@param cfg vim.lsp.Config
---@return vim.lsp.Config
local function guard_root(cfg)
  local markers = cfg.root_markers
  if cfg.root_dir or type(markers) ~= "table" then
    return cfg
  end
  local single_file = cfg.single_file ~= false
  local home = vim.fs.normalize(vim.uv.os_homedir() or "~")

  local function usable(dir)
    dir = vim.fs.normalize(dir)
    return dir ~= home and dir ~= "/"
  end

  cfg = vim.tbl_extend("force", cfg, {
    -- root_dir takes precedence over root_markers, so the markers are only read here.
    root_dir = function(bufnr, on_dir)
      local root = vim.fs.root(bufnr, markers)
      if root and usable(root) then
        return on_dir(root)
      end
      if not single_file or vim.bo[bufnr].buftype ~= "" then
        return
      end
      local name = vim.api.nvim_buf_get_name(bufnr)
      -- Only real files: skip scratch buffers and URI-style names (oil://, fugitive://, ...).
      if name == "" or name:find("^%w[%w+.-]*://") then
        return
      end
      local dir = vim.fs.dirname(vim.fs.normalize(vim.fn.fnamemodify(name, ":p")))
      on_dir(dir and usable(dir) and dir or nil)
    end,
  })
  cfg.single_file = nil -- ours, not part of vim.lsp.Config
  return cfg
end

--- Register server configs and enable the ones whose binary is installed.
--- A server whose executable is not on PATH is skipped silently (see :LspInfo).
---@param servers table<string, vim.lsp.Config>
function M.enable(servers)
  for name, cfg in pairs(servers) do
    cfg = guard_root(cfg)
    vim.lsp.config(name, cfg)

    local ok, resolved = pcall(function()
      return vim.lsp.config[name]
    end)
    local cmd = ok and resolved and resolved.cmd or cfg.cmd
    local exe = type(cmd) == "table" and cmd[1] or nil

    if exe and vim.fn.executable(exe) == 0 then
      M.missing[name] = exe
    else
      vim.lsp.enable(name)
      M.enabled[#M.enabled + 1] = name
    end
  end
end

--- Run `fn(client, buf)` whenever a client attaches to a buffer.
---@param fn fun(client: vim.lsp.Client, buf: integer)
function M.on_attach(fn)
  attach_handlers[#attach_handlers + 1] = fn
end

--- Format the buffer without blocking the editor.
---@param opts? table passed to vim.lsp.buf.format
function M.format(opts)
  vim.lsp.buf.format(vim.tbl_extend("force", { async = true }, opts or {}))
end

function M.setup()
  vim.diagnostic.config(config.get().lsp.diagnostics)

  vim.api.nvim_create_autocmd("LspAttach", {
    group = util.augroup("lsp"),
    callback = function(ev)
      local client = vim.lsp.get_client_by_id(ev.data.client_id)
      if not client then
        return
      end
      local max = config.get().lsp.max_bytes
      if max and vim.api.nvim_buf_get_offset(ev.buf, vim.api.nvim_buf_line_count(ev.buf)) > max then
        vim.schedule(function()
          if vim.api.nvim_buf_is_valid(ev.buf) then
            pcall(vim.lsp.buf_detach_client, ev.buf, client.id)
          end
        end)
        util.notify(("LSP: %s skipped for this file (larger than %d KB)"):format(client.name, max / 1024))
        return
      end
      for _, fn in ipairs(attach_handlers) do
        fn(client, ev.buf)
      end
    end,
  })

  vim.api.nvim_create_user_command("LspInfo", function()
    local lines = {}
    for _, client in ipairs(vim.lsp.get_clients({ bufnr = 0 })) do
      lines[#lines + 1] = ("%s  root: %s"):format(client.name, client.root_dir or "-")
    end
    if #lines == 0 then
      lines[1] = "No LSP clients attached to this buffer"
    end
    for name, exe in pairs(M.missing) do
      lines[#lines + 1] = ("%s: '%s' not found in PATH"):format(name, exe)
    end
    util.notify(table.concat(lines, "\n"))
  end, { desc = "Show LSP clients for this buffer and missing servers" })

  -- Newer Neovim has a built-in `:lsp` command (enable / disable / restart / stop); these
  -- stand-ins are only defined where it is missing.
  if vim.fn.exists(":lsp") ~= 2 then
    --- Names of the servers attached to the current buffer, or the one given.
    local function target_names(arg)
      if arg and arg ~= "" then
        return { arg }
      end
      local names = {}
      for _, client in ipairs(vim.lsp.get_clients({ bufnr = 0 })) do
        names[#names + 1] = client.name
      end
      return names
    end

    local function complete_names()
      local all = vim.list_extend({}, M.enabled)
      table.sort(all)
      return all
    end

    vim.api.nvim_create_user_command("LspStart", function(o)
      for _, name in ipairs(o.args ~= "" and { o.args } or M.enabled) do
        vim.lsp.enable(name)
      end
    end, { nargs = "?", complete = complete_names, desc = "Enable language servers (all, or the one named)" })

    vim.api.nvim_create_user_command("LspStop", function(o)
      for _, name in ipairs(target_names(o.args)) do
        vim.lsp.enable(name, false)
      end
    end, { nargs = "?", complete = complete_names, desc = "Stop the servers attached to this buffer (or the one named)" })

    -- Restart without a fixed delay: wait (polling, never blocking) until the old
    -- clients are really gone, force-stopping them after a while, then enable again.
    vim.api.nvim_create_user_command("LspRestart", function(o)
      local names = target_names(o.args)
      for _, name in ipairs(names) do
        vim.lsp.enable(name, false)
      end
      local waited, timer = 0, assert(vim.uv.new_timer())
      timer:start(
        50,
        50,
        vim.schedule_wrap(function()
          waited = waited + 50
          local alive = false
          for _, name in ipairs(names) do
            for _, client in ipairs(vim.lsp.get_clients({ name = name })) do
              alive = true
              if waited >= 2000 then
                pcall(client.stop, client, true)
              end
            end
          end
          if not alive or waited >= 4000 then
            timer:stop()
            timer:close()
            for _, name in ipairs(names) do
              vim.lsp.enable(name)
            end
          end
        end)
      )
    end, { nargs = "?", complete = complete_names, desc = "Restart the LSP clients attached to this buffer (or the one named)" })
  end

  vim.api.nvim_create_user_command("LspLog", function()
    vim.cmd.edit(vim.lsp.log.get_filename())
  end, { desc = "Open the LSP log" })
end

return M
