-- Which formatter runs for which filetype (mechanism: lua/core/format.lua).
-- Saving never waits for a formatter: it formats after the write, asynchronously.
-- Formatters that are not installed are skipped silently (:FormatInfo, :checkhealth core).
-- A filetype with no formatter available falls back to the LSP (config.format.lsp_fallback).
local format = require("core.format")

format.setup_formatters({
  stylua = {
    cmd = "stylua",
    args = { "--search-parent-directories", "--stdin-filepath", "$FILENAME", "-" },
  },
  ["clang-format"] = {
    cmd = "clang-format",
    args = { "--assume-filename=$FILENAME" },
  },
  rustfmt = {
    cmd = "rustfmt",
    -- Read from stdin, rustfmt cannot see Cargo.toml: take the edition from the
    -- nearest one (2021 when there is none).
    args = function(ctx)
      local edition = "2021"
      local manifest = vim.fs.find("Cargo.toml", { upward = true, path = ctx.dirname, type = "file" })[1]
      if manifest then
        local ok, lines = pcall(vim.fn.readfile, manifest)
        for _, line in ipairs(ok and lines or {}) do
          local e = line:match('^%s*edition%s*=%s*"(%d+)"')
          if e then
            edition = e
            break
          end
        end
      end
      return { "--edition", edition }
    end,
  },
  -- Import sorting first (exit 1 only means unfixable violations remain), then format.
  ruff_organize = {
    cmd = "ruff",
    args = { "check", "--select", "I", "--fix", "--quiet", "--stdin-filename", "$FILENAME", "-" },
    exit_codes = { 0, 1 },
  },
  ruff_format = {
    cmd = "ruff",
    args = { "format", "--stdin-filename", "$FILENAME", "-" },
  },
})

format.by_ft({
  lua = { "stylua" },
  c = { "clang-format" },
  cpp = { "clang-format" },
  rust = { "rustfmt" },
  python = { "ruff_organize", "ruff_format" },
  -- julia: no entry, so the LSP (JuliaFormatter via LanguageServer.jl) formats.
})
