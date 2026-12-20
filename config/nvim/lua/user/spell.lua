-- Per-buffer spell checking: the toggle follows the buffer, not the window.
-- 'spell' is window-local; the buffer variable remembers the choice and is
-- re-applied whenever the buffer is shown. `:set spell` and `:set nospell` update
-- it too, so the toggle, the option and z= always agree.
local function sync(buf)
  vim.wo.spell = vim.b[buf].spell_enabled == true
end

local group = vim.api.nvim_create_augroup("user_spell", { clear = true })

vim.keymap.set("n", "<leader>us", function()
  vim.wo.spell = not vim.wo.spell -- OptionSet records it in vim.b.spell_enabled
  require("core.util").notify("Spell check " .. (vim.wo.spell and "on" or "off"))
end, { desc = "Toggle spell check (buffer)" })

vim.api.nvim_create_autocmd("OptionSet", {
  group = group,
  pattern = "spell",
  callback = function(ev)
    vim.b[ev.buf].spell_enabled = vim.v.option_new == true or vim.v.option_new == 1 or vim.v.option_new == "1"
  end,
})

vim.api.nvim_create_autocmd("BufWinEnter", {
  group = group,
  callback = function(ev)
    sync(ev.buf)
  end,
})
