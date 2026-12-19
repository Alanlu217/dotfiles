-- Parameter viewer: LSP signature help, opened when a trigger character of the attached
-- servers is typed (usually "(" and ","). Everything else is Neovim's own: the window is
-- vim.lsp.buf.signature_help (styled by 'winborder'), and <C-s> opens it by hand.
--
-- Mechanism only; no keymaps are defined here (see lua/user/keymaps.lua).
local config = require("core.config")
local util = require("core.util")

local M = {}

--- Trigger characters of the servers attached to the current buffer.
---@return table<string, true>
local function triggers()
  local set = {}
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = 0, method = "textDocument/signatureHelp" })) do
    local provider = client.server_capabilities.signatureHelpProvider or {}
    for _, key in ipairs({ "triggerCharacters", "retriggerCharacters" }) do
      for _, ch in ipairs(provider[key] or {}) do
        set[ch] = true
      end
    end
  end
  return set
end

function M.setup()
  local cfg = config.get().signature
  if not (cfg.enabled and cfg.auto) then
    return
  end
  vim.api.nvim_create_autocmd("InsertCharPre", {
    group = util.augroup("signature"),
    callback = function()
      if triggers()[vim.v.char] then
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
