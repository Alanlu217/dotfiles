local scheme = "catppuccin"
local background = "#10101D"

-- A scheme paints most groups (SignColumn, LineNr, CursorLine, StatusLine, floats, ...)
-- with the same colour as Normal. Replacing only Normal would leave bands of the old
-- colour, so every group that shared Normal's background gets the new one. Re-applied
-- on every :colorscheme, which otherwise wipes the override.
local function overrides()
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  local old = normal.bg
  vim.api.nvim_set_hl(0, "Normal", vim.tbl_extend("force", normal, { bg = background }))
  if not old then
    return
  end
  local target = tonumber(background:sub(2), 16)
  for name in pairs(vim.api.nvim_get_hl(0, {})) do
    local hl = vim.api.nvim_get_hl(0, { name = name, link = false })
    if name ~= "Normal" and hl.bg == old then
      hl.bg = target
      vim.api.nvim_set_hl(0, name, hl)
    end
  end
end

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("user_theme", { clear = true }),
  callback = overrides,
})

-- The scheme is optional: fall back to the default if it isn't installed.
if not pcall(vim.cmd.colorscheme, scheme) then
  overrides()
end
