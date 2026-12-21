-- Framework defaults. Override any of these from lua/user/config.lua.
local util = require("core.util")

local M = {}

---@type table
M.defaults = {
  picker = {
    width = 0.6, -- fraction of the editor
    height = 0.6,
    border = nil, -- nil = the global 'winborder' (set in lua/user/options.lua)
    prompt = "> ",
    max_results = 200,
    max_files = 100000,
    hidden = true,
    respect_ignore = true, -- rg skips what .gitignore / .ignore list (inside a git work tree); false = list everything
    ignore = { ".git", "node_modules", "target", ".direnv", "result", "__pycache__" },
    override_ui_select = true, -- route vim.ui.select (LSP code actions, etc.) through the picker
    grep = {
      regex = true,          -- patterns are regex (a leading ' in the query forces plain text); false = always plain text
      min_query = 2,         -- characters typed before searching
      max_filesize = 1048576, -- larger files are skipped
      max_text = 200,        -- bytes of each matching line shown
    },
    -- File/text preview. Only pickers whose source provides a preview resolver show it (files,
    -- recent, ...). The picker is a centred box; the preview goes beside the list on wide
    -- editors (min_columns), below it on narrower but tall ones (min_lines), else it is hidden.
    preview = {
      enabled = true,         -- false = never show a preview
      width = 0.5,            -- side by side: fraction of the picker taken by the preview pane
      picker_width = 0.85,    -- fraction of the editor the picker spans while a preview is shown (replaces `width`)
      min_columns = 100,      -- editors at least this wide put the preview beside the list
      min_lines = 28,         -- narrower editors at least this tall put it below the list; shorter ones have none
      bottom_height = 0.85,   -- below the list: fraction of the editor height the picker spans
      bottom_fraction = 0.45, -- below the list: fraction of the picker taken by the preview pane
      max_filesize = 1048576, -- bytes read per file; the rest is cut off (and said so in the title)
      highlight_max_bytes = 262144, -- files larger than this are shown without treesitter highlighting
      debounce = 40,          -- minimum ms between preview updates while moving or typing
      cache = 20,             -- previewed files kept in memory per picker session
      wrap = true,
      -- Per source (files, buffers, recent, grep, symbols, workspace_symbols, diagnostics,
      -- keymaps): false = no preview there, or a table overriding any setting above.
      sources = {
        -- grep = { width = 0.6 },
        -- keymaps = false,
      },
    },
    -- Keymap picker (<leader>k).
    keymaps = {
      builtin = false,        -- start with Neovim's built-in commands listed (toggle inside the picker)
      toggle = { "<C-b>" },   -- prompt key that shows / hides the built-in commands
      -- Extra entries always listed (tagged [custom]), e.g. text objects or sequences that
      -- aren't mappings. `mode` is a string of mode letters; `run` (keys or a function) is what
      -- <CR> does, default: type `lhs`.
      --   { mode = "n", lhs = "gd", desc = "Go to definition" },
      custom = {},
    },
    keys = {
      next = { "<C-n>", "<Down>", "<C-j>" },
      prev = { "<C-p>", "<Up>", "<C-k>" },
      page_down = { "<C-d>" },
      page_up = { "<C-u>" },
      close = { "<Esc>", "<C-c>" },
      split = { "<C-s>" },
      vsplit = { "<C-v>" },
      tab = { "<C-t>" },
      browse = { "<C-e>" }, -- files / recent: open the file browser at the selected entry
      preview_toggle = { "<tab>" },
      preview_down = { "<A-d>" },
      preview_up = { "<A-u>" },
    },
  },

  -- Saved directories and switching between them (core.projects).
  projects = {
    file = vim.fs.joinpath(vim.fn.stdpath("data"), "projects.json"),
    scope = "global",   -- default scope for :Project: "global" (:cd) | "tab" (:tcd) | "window" (:lcd)
    open_files = false, -- after switching open the file picker (true) or the file browser ("browser") in the project
  },

  -- Editable file browser (core.files). Global keys (<leader>e / <leader>E) are in lua/user/keymaps.lua.
  -- Opened from the browser, <leader>f / g / x / X / oa act on the browsed directory.
  files = {
    hidden = true,        -- show dotfiles (toggled with the `hidden` key)
    confirm = true,       -- list the planned changes and ask before applying (creating alone never asks)
    diff_numbers = true,  -- colour line numbers of pending edits like git signs (add / change / delete); false keeps the numbers, drops the colour
    colors = true,        -- colour names by kind (FilesDirectory/File/Executable/Link/LinkDir/LinkBroken/Special) and show link targets
    hijack_netrw = true,  -- `nvim some/dir` and :edit dir open the browser
    -- Floating preview of the entry under the cursor; unset values come from picker.preview.
    preview = { enabled = true, width = 0.5, min_columns = 80, debounce = 40 },
    keys = {                 -- buffer-local, normal mode
      open = { "<CR>" },
      split = { "<C-s>" },
      vsplit = { "<C-v>" },
      tab = { "<C-t>" },
      parent = { "-" },
      lcd = { "gcl" },       -- :lcd to the browsed directory (window)
      tcd = { "gct" },       -- :tcd (tab)
      cd = { "gcg" },        -- :cd (global)
      hidden = { "g." },
      refresh = { "<C-l>" },
      preview_toggle = { "<Tab>" },
      preview_down = { "<A-d>" },
      preview_up = { "<A-u>" },
      yank_path = { "gy" },
      system_open = { "gx" },
      help = { "g?" },
    },
  },

  terminal = {
    default = "full",     -- :Term without an argument: "full" (this window) | "bottom" | "right" | "float"
    remote = true,        -- `nvim file` inside a terminal opens the file here instead of nesting
    -- Fractions (0 < x < 1) of the editor, or absolute lines/columns (>= 1).
    bottom_height = 0.3,  -- <leader>x
    right_width = 0.5,    -- <leader>X
    autoinsert = true,    -- enter terminal-mode when focusing a live terminal
    close_on_exit = true, -- close on exit status 0; failures stay visible
    hide_numbers = true,
    float = { width = 0.8, height = 0.8, border = nil }, -- border nil = 'winborder'
  },

  -- Insert-mode completion is Neovim's own ('autocomplete', 'complete', 'completeopt' in
  -- lua/user/options.lua) with the LSP source from vim.lsp.completion (core.completion).
  completion = {
    enabled = true,
    lsp = true, -- feed language-server completions to the native menu
  },

  -- Parameter viewer (core.signature): LSP signature help opened by the servers' trigger
  -- characters (usually "(" and ","). <C-s> opens it by hand (Neovim's own mapping).
  signature = {
    enabled = true,
    auto = true,
  },

  -- Typst preview through tinymist (core.typst_preview).
  typst_preview = {
    follow = true,        -- scroll the preview as the cursor moves (toggle: :TypstPreviewFollow)
    follow_insert = true, -- also while typing
    debounce = 60,        -- ms between a cursor move and the scroll request
    jump_center = true,   -- centre the line after a click in the preview jumps to it
    theme = "light",      -- preview colours: "auto" (browser), "light" or "dark" (toggle: :TypstPreviewTheme)
    args = {},            -- extra `tinymist preview` arguments (--invert-colors is set by `theme`)
    browser = nil,        -- command (list) to open the url with, e.g. { "firefox", "--new-window" }; nil = system default
  },

  -- Formatting: formatters and the filetype mapping live in lua/user/format.lua.
  format = {
    enabled = true,
    on_save = true,            -- starting value of vim.g.format_on_save (toggled with :FormatToggle)
    timeout_ms = 5000,         -- per formatter / language-server request; formatting is async, this only kills runaways
    quit_wait_ms = 500,        -- ":wq" waits at most this long for a format that is still running
    lsp_fallback = "fallback", -- "fallback": LSP only when no formatter is available | "always" | "never"
    max_bytes = 1048576,       -- buffers larger than this are not formatted on save
  },

  -- Treesitter highlighting (core.treesitter). Parsers are not built here: Neovim
  -- uses any parser/<lang>.so + queries/<lang>/highlights.scm on the 'runtimepath'.
  treesitter = {
    enabled = true,
    disable = {},                                       -- filetypes that keep regex syntax
    folding = true,                                     -- foldmethod=expr with treesitter folds where highlighting runs
    max_bytes = 1048576,                                -- buffers larger than this keep regex syntax
    languages = { "lua", "c", "cpp", "rust", "typst" }, -- what :checkhealth core reports on
  },

  -- Smart indentation (core.indent): per-file indent style detection and a smarter <CR>.
  indent = {
    detect = {
      enabled = true,
      max_lines = 1000,                   -- lines read from the top of the file
      min_votes = 3,                      -- indented lines that must agree before anything changes
      sizes = { 2, 3, 4, 8 },             -- space widths worth considering
      ignore = { "help", "gitcommit", "gitrebase", "diff" }, -- filetypes that keep your defaults
    },
    expand_pairs = true,                  -- <CR> between any auto pair ((), {}, "", $$ in typst, ...) opens an indented line between them
    openers = {                           -- <CR> after ( [ { indents, where no indent script does it already
      enabled = true,
      skip = { "text", "markdown", "gitcommit", "help", "mail" },
    },
  },

  -- Auto pairs (core.autopairs). Timid on purpose: when in doubt it types just the key.
  autopairs = {
    enabled = true,
    pairs = { ["("] = ")", ["["] = "]", ["{"] = "}", ['"'] = '"', ["'"] = "'", ["`"] = "`" },
    filetype_pairs = { typst = { ["$"] = "$" } }, -- extra pairs, only in that filetype (typst math)
    next_chars = ")]},;", -- besides whitespace and end of line, what may follow the cursor for a pair to be made
    -- Per filetype: false = no pairs at all, or { [key] = false } to drop single keys.
    filetypes = {
      text = false, gitcommit = false, gitrebase = false, help = false, mail = false,
      vim = { ['"'] = false },                       -- " starts a comment
      markdown = { ["'"] = false },
      rust = { ["'"] = false },                      -- lifetimes
    },
    -- Letters that may stand right before an opening quote (f"..", b'..'), per filetype.
    string_prefixes = { python = "[rRbBfFuU]", rust = "[brc]" },
  },

  -- Git status in the statusline and inline blame (core.git).
  git = {
    enabled = true,
    refresh_ms = 200,                                                    -- debounce for status refreshes
    untracked = true,                                                    -- count untracked files (turn off in huge repos)
    symbols = { ahead = "^", behind = "v", staged = "+", modified = "~", untracked = "?", conflict = "!" },
    signs = {                                                            -- added / changed / deleted lines in the sign column (core.gitsigns)
      enabled = true,                                                    -- starting value of vim.g.git_signs (toggled with :GitSignsToggle)
      delay = 100,                                                       -- ms after the last edit before the diff is recomputed
      priority = 6,                                                      -- below diagnostics (10), so an error still wins the column
      symbols = false,                                                   -- false: no sign-column symbols, only colour the line number (implies numhl)
      numhl = true,                                                      -- true also colours the line number of changed lines
      untracked = true,                                                  -- show every line of an untracked (not ignored) file as added
      max_bytes = 1048576,                                               -- buffers larger than this get no signs
      text = { add = "+", change = "~", delete = "_", topdelete = "-" }, -- 1-2 cells each
    },
    blame = {
      enabled = false,                         -- starting value of vim.g.git_blame (toggled with :GitBlameToggle)
      delay = 150,                             -- ms the cursor must rest on a line before blame is requested
      prefix = "  ",                           -- put in front of the virtual text
      format = "{author}, {time} - {summary}", -- also {sha}
      uncommitted = "Not committed yet",
      max_bytes = 1048576,                     -- buffers larger than this are not blamed (they are piped to git)
    },
  },

  -- Statusline (core.statusline); layout is in render() there.
  statusline = {
    enabled = true,
  },

  lsp = {
    max_bytes = 1048576, -- language servers are detached from buffers larger than this (nil = never)
    -- Passed to vim.diagnostic.config().
    diagnostics = {
      severity_sort = true,
      underline = true,
      update_in_insert = false,
      signs = true,
      virtual_text = { spacing = 2, prefix = ">" },
      float = { source = true }, -- border follows 'winborder'
    },
  },
}

local cached

---@return table
function M.get()
  if not cached then
    local ok, user = pcall(require, "user.config")
    cached = util.deep_merge(M.defaults, (ok and type(user) == "table") and user or {})
  end
  return cached
end

return M
