-- Insert-mode completion on Neovim's own machinery:
--
--   * the menu, fuzzy matching and the documentation popup are 'autocomplete',
--     'complete' and 'completeopt' (set in lua/user/options.lua);
--   * language servers feed it through vim.lsp.completion, enabled per client on attach;
--   * snippets are expanded by vim.snippet.
--
--   :Completion [on|off|toggle]    switch 'autocomplete' (the menu while typing)
--
--   require("core.completion").tab() / .s_tab()   keys for <expr> insert mappings:
--       Tab accepts the highlighted entry (the first one when none is highlighted), else
--       jumps to the next snippet stop, else is a plain <Tab>; <S-Tab> goes back.
--   require("core.completion").trigger()          open the menu now
--
-- Mechanism only; no options and no keymaps are defined here (see lua/user/).
local config = require("core.config")
local util = require("core.util")

local M = {}

---@return string
function M.tab()
  if vim.fn.pumvisible() == 1 then
    if vim.fn.complete_info({ "selected" }).selected == -1 then
      return "<C-n><C-y>"
    end
    return "<C-y>"
  end
  if vim.snippet.active({ direction = 1 }) then
    return "<Cmd>lua vim.snippet.jump(1)<CR>"
  end
  return "<Tab>"
end

---@return string
function M.s_tab()
  if vim.fn.pumvisible() == 1 then
    return "<C-p>"
  end
  if vim.snippet.active({ direction = -1 }) then
    return "<Cmd>lua vim.snippet.jump(-1)<CR>"
  end
  return "<S-Tab>"
end

--- Open the menu now, even with nothing typed: the language servers if one is attached,
--- otherwise the words of the open buffers.
function M.trigger()
  if #vim.lsp.get_clients({ bufnr = 0, method = "textDocument/completion" }) > 0 then
    vim.lsp.completion.get()
  else
    vim.api.nvim_feedkeys(vim.keycode("<C-n>"), "n", false)
  end
end

function M.setup()
  local cfg = config.get().completion
  if not cfg.enabled then
    return
  end

  if cfg.lsp then
    vim.api.nvim_create_autocmd("LspAttach", {
      group = util.augroup("completion"),
      callback = function(ev)
        local client = vim.lsp.get_client_by_id(ev.data.client_id)
        if client and client:supports_method("textDocument/completion", ev.buf) then
          vim.lsp.completion.enable(true, client.id, ev.buf, { autotrigger = true })
        end
      end,
    })
  end

  vim.api.nvim_create_user_command("Completion", function(o)
    local arg = o.args
    local on
    if arg == "on" then
      on = true
    elseif arg == "off" then
      on = false
    elseif arg == "" or arg == "toggle" then
      on = not vim.o.autocomplete
    else
      util.notify("Completion: expected on, off or toggle", vim.log.levels.ERROR)
      return
    end
    vim.o.autocomplete = on
    util.notify("Completion " .. (on and "on" or "off"))
  end, {
    nargs = "?",
    complete = function()
      return { "on", "off", "toggle" }
    end,
    desc = "Switch the completion menu while typing (on|off|toggle)",
  })
end

return M
