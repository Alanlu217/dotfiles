-- Which language servers to run, and what to bind when one attaches.
-- Servers whose executable is not installed are skipped silently (:LspInfo).
local lsp = require("core.lsp")

lsp.enable({
  lua_ls = {
    cmd = { "lua-language-server" },
    filetypes = { "lua" },
    root_markers = { ".luarc.json", ".luarc.jsonc", ".stylua.toml", "stylua.toml", ".git" },
    settings = {
      Lua = {
        runtime = { version = "LuaJIT" },
        diagnostics = { globals = { "vim" } },
        workspace = {
          checkThirdParty = false,
          library = { vim.env.VIMRUNTIME, "${3rd}/luv/library" },
          -- Bound the initial scan so a big directory cannot keep the server busy for minutes.
          maxPreload = 2000,
          preloadFileSize = 200,
        },
        telemetry = { enable = false },
      },
    },
  },

  clangd = {
    -- -j and the in-memory PCH keep clangd from taking every core and a lot of disk.
    cmd = { "clangd", "--background-index", "-j=2", "--pch-storage=memory" },
    filetypes = { "c", "cpp" },
    root_markers = { "compile_commands.json", ".clangd", "Makefile", ".git" },
  },

  rust_analyzer = {
    cmd = { "rust-analyzer" },
    filetypes = { "rust" },
    root_markers = { "Cargo.toml", "rust-project.json", ".rust-project.json", ".git" },
    settings = {
      ["rust-analyzer"] = { cachePriming = { numThreads = 2 } },
    },
  },

  tinymist = {
    cmd = { "tinymist" },
    filetypes = { "typst" },
    root_markers = { "typst.toml", ".git" },
  },

  zls = {
    cmd = { "zls" },
    filetypes = { "zig" },
    root_markers = { "build.zig", ".git" },
  },

  -- Python: ruff handles lint, fixes, formatting and import sorting; ty handles
  -- types, hover, completion and navigation. Install: `uv tool install ruff ty`.
  ruff = {
    cmd = { "ruff", "server" },
    filetypes = { "python" },
    root_markers = { "pyproject.toml", "ruff.toml", ".ruff.toml", ".git" },
  },

  ty = {
    cmd = { "ty", "server" },
    filetypes = { "python" },
    root_markers = { "ty.toml", "pyproject.toml", ".git" },
  },

  -- Julia: LanguageServer.jl from its own environment so it never pollutes a
  -- project. One-time install:
  --   julia --project=@nvim-lspconfig -e 'using Pkg; Pkg.add("LanguageServer")'
  julials = {
    cmd = {
      "julia",
      "--startup-file=no",
      "--history-file=no",
      "-e",
      [[
        # Load LanguageServer from its own env, then restore the load path so the
        # project it analyses is the user's, not the server's.
        pushfirst!(LOAD_PATH, joinpath(DEPOT_PATH[1], "environments", "nvim-lspconfig"))
        using LanguageServer
        popfirst!(LOAD_PATH)
        depot_path = get(ENV, "JULIA_DEPOT_PATH", "")
        project_path = dirname(something(
          Base.current_project(),
          get(Base.load_path(), 1, nothing),
          Base.load_path_expand("@v#.#"),
        ))
        server = LanguageServer.LanguageServerInstance(stdin, stdout, project_path, depot_path)
        server.runlinter = false # the linter is the slow part; set true to get lint diagnostics
        run(server)
      ]],
    },
    filetypes = { "julia" },
    root_markers = { "Project.toml", "JuliaProject.toml", ".git" },
  },
})

vim.api.nvim_create_autocmd("FileType", {
  group = vim.api.nvim_create_augroup("user_lsp_zig", { clear = true }),
  pattern = "zig",
  callback = function()
    vim.opt_local.iskeyword:remove("@-@")
  end,
})

lsp.on_attach(function(client, buf)
  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, desc = desc })
  end

  -- ty owns hover; ruff's hover would only duplicate it.
  if client.name == "ruff" then
    client.server_capabilities.hoverProvider = false
  end

  map("gd", vim.lsp.buf.definition, "Go to definition")
  map("gD", vim.lsp.buf.declaration, "Go to declaration")
  map("<leader>ld", vim.diagnostic.open_float, "Line diagnostics")

  if client:supports_method("textDocument/inlayHint", buf) then
    map("<leader>lh", function()
      local on = vim.lsp.inlay_hint.is_enabled({ bufnr = buf })
      vim.lsp.inlay_hint.enable(not on, { bufnr = buf })
    end, "Toggle inlay hints")
  end

  if client.name == "zls" then
    local provider = client.server_capabilities.completionProvider
    if provider then
      local chars = provider.triggerCharacters or {}
      if not vim.tbl_contains(chars, "@") then
        table.insert(chars, "@")
      end
      provider.triggerCharacters = chars
    end
  end
end)
