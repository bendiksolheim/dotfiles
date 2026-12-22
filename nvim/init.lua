-- General settings
vim.opt.number = true
vim.opt.relativenumber = true
vim.opt.undofile = true
vim.g.mapleader = " "

vim.opt.expandtab = true
vim.opt.tabstop = 4
vim.opt.shiftwidth = 4
vim.opt.termguicolors = true
vim.opt.cursorline = true
vim.opt.showmatch = true

vim.opt.incsearch = true
vim.opt.ignorecase = true

-- Use the system clipboard for yank, delete and paste
vim.opt.clipboard = "unnamedplus"

vim.cmd.colorscheme("habamax")


-- Load plugin manager
require("config.pack")

-- LSP setup
vim.lsp.config("rust_analyzer", {
    cmd = { "rust-analyzer" },
    filetypes = { "rust" },
    root_markers = { "Cargo.toml", ".git" }
})
vim.lsp.enable("rust_analyzer")
