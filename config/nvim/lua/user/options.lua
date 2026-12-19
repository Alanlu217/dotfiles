-- Leader must be set before any mapping is created.
vim.g.mapleader = " "
vim.g.maplocalleader = " "

local opt = vim.opt

-- UI
opt.number = true
opt.cursorline = true
opt.signcolumn = "number" -- no separate column; diagnostic signs replace the line number on their line
opt.scrolloff = 8
opt.splitright = true
opt.splitbelow = true
opt.list = true
opt.listchars = { tab = "> ", trail = "-", nbsp = "+" }
opt.breakindent = true
opt.shortmess:append("I")
opt.mouse = "a"
opt.winborder = "solid"
opt.pumborder = "solid" -- completion menu matches the floats

-- Behaviour
opt.timeoutlen = 400
opt.confirm = true
opt.foldlevelstart = 99 -- start with every fold open
opt.undofile = true
opt.inccommand = "split"
opt.scrollback = 100000

-- Completion (see lua/core/completion.lua): Neovim's own menu while typing. Sources: current
-- buffer, other windows, other loaded buffers, then the language server (omnifunc).
-- Nothing is selected until you move or press <Tab>; matches are fuzzy-ranked.
opt.autocomplete = true
opt.complete = { ".", "w", "b", "o" }
opt.completeopt = { "menu", "menuone", "noselect", "popup", "fuzzy" }
opt.pumheight = 10
opt.shortmess:append("c") -- no "match 1 of N" / "-- Complete --" messages while typing

-- Search
opt.ignorecase = true
opt.smartcase = true

-- Indentation: 2-space soft tabs
opt.expandtab = true
opt.tabstop = 2
opt.shiftwidth = 2
opt.softtabstop = 2
opt.smartindent = true

-- Spelling
opt.spelllang = "en_au"
