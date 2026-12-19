vim.api.nvim_create_autocmd("ColorScheme", {
  callback = function()
    for _, g in ipairs({ "Normal", "NormalNC", "NormalFloat", "SignColumn", "EndOfBuffer" }) do
      vim.api.nvim_set_hl(0, g, { bg = "none" })
    end
  end,
})
vim.cmd.colorscheme("catppuccin")
