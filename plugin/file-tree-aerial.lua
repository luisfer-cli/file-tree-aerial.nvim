if vim.g.loaded_file_tree_aerial then return end
vim.g.loaded_file_tree_aerial = true

local aerial = require("file-tree-aerial")
aerial.setup()

vim.api.nvim_create_user_command("FileTreeAerial", aerial.toggle, {})
vim.api.nvim_create_user_command("FileTreeAerialRefresh", aerial.refresh, {})
