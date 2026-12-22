local gh = function(repo) return "https://github.com/" .. repo end

vim.pack.add({
  -- Fuzzy finder (requires the fzf binary on PATH)
  gh("junegunn/fzf"),
  gh("junegunn/fzf.vim"),

  -- File tree, with its dependencies
  gh("nvim-lua/plenary.nvim"),
  gh("MunifTanjim/nui.nvim"),
  gh("nvim-tree/nvim-web-devicons"),
  { src = gh("nvim-neo-tree/neo-tree.nvim"), version = "v3.x" },
})

local map = vim.keymap.set
map("n", "<Leader><Leader>", "<Cmd>Files<CR>", { desc = "Find files" })
map("n", "<Leader>,", "<Cmd>Buffers<CR>", { desc = "Find buffers" })
map("n", "<Leader>/", "<Cmd>Rg<CR>", { desc = "Search project" })
map("n", "<Leader>op", "<Cmd>Neotree toggle<CR>", { desc = "Toggle file tree" })
