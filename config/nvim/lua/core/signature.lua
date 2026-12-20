-- Parameter viewer: LSP signature help, opened when a trigger character of the attached
-- servers is typed (usually "(" and ","). Everything else is Neovim's own: the window is
-- vim.lsp.buf.signature_help (styled by 'winborder'), and <C-s> opens it by hand.
--
-- Mechanism only; no keymaps are defined here (see lua/user/keymaps.lua).
local config = require("core.config")
local util = require("core.util")

local M = {}

--- Trigger characters of the servers attached to `buf`.
---@param buf integer
---@return table<string, true>
local function triggers(buf)
  local set = {}
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf, method = "textDocument/signatureHelp" })) do
    local provider = client.server_capabilities.signatureHelpProvider or {}
    for _, key in ipairs({ "triggerCharacters", "retriggerCharacters" }) do
      for _, ch in ipairs(provider[key] or {}) do
        set[ch] = true
      end
    end
  end
  return set
end

local cache = {} ---@type table<integer, table<string, true>> buffer -> trigger characters

--- `triggers()` per buffer: asking the clients on every typed character is wasted work.
---@param buf integer
---@return table<string, true>
local function cached_triggers(buf)
  local set = cache[buf]
  if not set then
    set = triggers(buf)
    cache[buf] = set
  end
  return set
end

function M.setup()
  local cfg = config.get().signature
  if not (cfg.enabled and cfg.auto) then
    return
  end
  local group = util.augroup("signature")
  -- Servers coming and going change the set. LspDetach fires before the client is gone from
  -- get_clients(), so it is dropped again once that has happened.
  vim.api.nvim_create_autocmd({ "LspAttach", "LspDetach" }, {
    group = group,
    callback = function(ev)
      cache[ev.buf] = nil
      vim.schedule(function()
        cache[ev.buf] = nil
      end)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev)
      cache[ev.buf] = nil
    end,
  })
  vim.api.nvim_create_autocmd("InsertCharPre", {
    group = group,
    callback = function(ev)
      if cached_triggers(ev.buf)[vim.v.char] then
        vim.schedule(function()
          if vim.api.nvim_get_mode().mode:sub(1, 1) == "i" then
            vim.lsp.buf.signature_help({ focusable = false, silent = true })
          end
        end)
      end
    end,
  })
end

return M
