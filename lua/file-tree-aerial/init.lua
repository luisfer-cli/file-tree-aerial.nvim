local M = {}

local state = {
  buf = nil,
  win = nil,
  source = nil,
  source_win = nil,
  symbols = {},
  rows = {},
  root = nil,
  expanded = {},
  git_lines = {},
  opts = {},
  request_id = 0,
}

local defaults = {
  width = 34,
  position = "left",
  auto_open = false,
  show_git = true,
  symbol_icons = {
    File = "󰈔",
    Class = "󰠱",
    Function = "󰊕",
    Method = "󰆧",
    Interface = "󰜰",
    Struct = "󰙅",
    Enum = "󰕘",
    Variable = "󰫧",
  },
}
state.opts = defaults

-- These node names cover the common grammars without requiring nvim-treesitter.
local kinds = {
  class = { class = "Class", class_declaration = "Class", class_definition = "Class", class_specifier = "Class" },
  interface = { interface_declaration = "Interface", interface = "Interface" },
  struct = { struct_specifier = "Struct", struct_declaration = "Struct", type_spec = "Struct" },
  enum = { enum_specifier = "Enum", enum_declaration = "Enum" },
  function_ = {
    function_declaration = "Function", function_definition = "Function",
    function_item = "Function", function_expression = "Function",
    function_statement = "Function", arrow_function = "Function",
    method_definition = "Method", method_declaration = "Method",
    method = "Method", constructor = "Method",
  },
}

local name_fields = { "name", "declarator", "type", "field_identifier", "property_identifier" }

local lsp_kinds = {
  [2] = "Module", [5] = "Class", [6] = "Method", [7] = "Property",
  [8] = "Field", [10] = "Enum", [11] = "Interface", [12] = "Function",
  [13] = "Variable", [23] = "Struct",
}

local function symbol_kind(node)
  local type = node:type()
  for group, values in pairs(kinds) do
    if values[type] then return values[type] end
  end
  return nil
end

local function node_name(node)
  for _, field in ipairs(name_fields) do
    local child = node:field(field)[1]
    if child then
      local text = vim.treesitter.get_node_text(child, state.source)
      if text and text ~= "" then return text:gsub("%s+", " ") end
    end
  end

  for child in node:iter_children() do
    local type = child:type()
    if type:find("identifier") or type == "name" or type == "type_identifier" then
      return vim.treesitter.get_node_text(child, state.source)
    end
  end
  return nil
end

local function collect_symbols(node, depth, out)
  local kind = symbol_kind(node)
  if kind then
    local name = node_name(node)
    if name then
      local start_row, _, end_row = node:range()
      out[#out + 1] = {
        name = name,
        kind = kind,
        depth = depth,
        line = start_row + 1,
        end_line = end_row + 1,
      }
      depth = depth + 1
    end
  end
  for child in node:iter_children() do
    collect_symbols(child, depth, out)
  end
end

local function fallback_symbols()
  local result = {}
  local lines = vim.api.nvim_buf_get_lines(state.source, 0, -1, false)
  for line_no, line in ipairs(lines) do
    local name = line:match("^%s*class%s+([%w_]+)")
    local kind = name and "Class"
    if not name then
      name = line:match("^%s*function%s+([%w_%.:]+)") or line:match("^%s*def%s+([%w_]+)")
      kind = name and "Function"
    end
    if name then result[#result + 1] = { name = name, kind = kind, line = line_no, end_line = line_no } end
  end
  return result
end

local function git_ranges()
  if not state.opts.show_git or vim.fn.executable("git") == 0 then return {} end
  local file = vim.api.nvim_buf_get_name(state.source)
  if file == "" then return {} end
  local root = vim.fn.systemlist({ "git", "-C", vim.fn.fnamemodify(file, ":h"), "rev-parse", "--show-toplevel" })[1]
  if not root or vim.v.shell_error ~= 0 then return {} end
  root = vim.fn.fnamemodify(root, ":p"):gsub("/$", "")
  local absolute = vim.fn.fnamemodify(file, ":p")
  if absolute:sub(1, #root) ~= root then return {} end
  local relative = absolute:sub(#root + 2)
  local output = vim.fn.systemlist({ "git", "-C", root, "diff", "HEAD^", "HEAD", "--unified=0", "--", relative })
  if vim.v.shell_error ~= 0 then return {} end

  local ranges = {}
  for _, line in ipairs(output) do
    local start, count = line:match("^@@ %-%d+[,%.]?%d* %+([%d]+),?([%d]*)")
    if start then
      start, count = tonumber(start), tonumber(count)
      count = count == 0 and 1 or (count or 1)
      for row = start, start + count - 1 do ranges[row] = true end
    end
  end
  return ranges
end

local function is_git_modified(symbol)
  for row = symbol.line, symbol.end_line do
    if state.git_lines[row] then return true end
  end
  return false
end

local function project_root()
  if vim.fs and vim.fs.root then
    return vim.fs.root(state.source, { ".git" }) or vim.fn.getcwd()
  end
  return vim.fn.fnamemodify(vim.fn.systemlist({ "git", "-C", vim.fn.expand("%:p:h"), "rev-parse", "--show-toplevel" })[1] or "", ":p")
end

local function add_tree_rows(lines, directory, depth)
  local source_path = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(state.source), ":p")
  local entries = {}
  for name, type in vim.fs.dir(directory) do
    if name ~= ".git" then
      entries[#entries + 1] = {
        name = name,
        type = type,
        path = vim.fs.joinpath(directory, name),
      }
    end
  end
  table.sort(entries, function(a, b)
    if a.type ~= b.type then return a.type == "directory" end
    return a.name:lower() < b.name:lower()
  end)

  for _, entry in ipairs(entries) do
    local is_directory = entry.type == "directory"
    lines[#lines + 1] = {
      text = string.rep("  ", depth) .. (is_directory and (state.expanded[entry.path] and "▾ " or "▸ ") or "├ ") .. entry.name,
      kind = is_directory and "directory" or "file",
      path = entry.path,
    }
    if is_directory and state.expanded[entry.path] then
      add_tree_rows(lines, entry.path, depth + 1)
    elseif not is_directory and entry.path == source_path then
      for _, symbol in ipairs(state.parsed or {}) do
        local mark = is_git_modified(symbol) and " ●" or ""
        lines[#lines + 1] = {
          text = string.rep("  ", depth + 1)
            .. (state.opts.symbol_icons[symbol.kind] or "·") .. " " .. symbol.name .. mark,
          kind = "symbol",
          symbol = symbol,
        }
      end
    end
  end
end

local function expand_source_path()
  local directory = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(state.source), ":p:h")
  while directory and directory ~= "" and directory:sub(1, #state.root) == state.root do
    state.expanded[directory] = true
    if directory == state.root then break end
    directory = vim.fn.fnamemodify(directory, ":h")
  end
end

local function render()
  if not state.buf or not vim.api.nvim_buf_is_valid(state.buf) then return end
  local lines = {}
  state.rows = {}
  lines[#lines + 1] = (state.opts.symbol_icons.File or "·") .. " " .. vim.fn.fnamemodify(state.root, ":t")
  lines[#lines + 1] = ""
  add_tree_rows(lines, state.root, 0)
  if #lines == 2 then lines[#lines + 1] = "  (no project files found)" end
  for row, entry in ipairs(lines) do
    if type(entry) == "table" then
      state.rows[row] = entry
      lines[row] = entry.text
    end
  end

  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(state.buf, -1, 0, -1)
  for row, item in pairs(state.rows) do
    if item.kind == "symbol" and is_git_modified(item.symbol) then
      vim.api.nvim_buf_add_highlight(state.buf, -1, "DiagnosticWarn", row - 1, 0, -1)
    end
  end
end

local function close()
  if state.win and vim.api.nvim_win_is_valid(state.win) then vim.api.nvim_win_close(state.win, true) end
  state.win, state.buf, state.source_win = nil, nil, nil
end

local function select_symbol()
  local item = state.rows[vim.api.nvim_win_get_cursor(0)[1]]
  if not item or not state.source or not vim.api.nvim_buf_is_valid(state.source) then return end
  if item.kind == "directory" then
    state.expanded[item.path] = not state.expanded[item.path]
    render()
    return
  end
  if item.kind == "file" then
    if state.source_win and vim.api.nvim_win_is_valid(state.source_win) then
      vim.api.nvim_set_current_win(state.source_win)
      vim.cmd("edit " .. vim.fn.fnameescape(item.path))
      state.source = vim.api.nvim_get_current_buf()
      state.root = project_root()
      state.expanded[state.root] = true
      expand_source_path()
      M.refresh()
      vim.api.nvim_set_current_win(state.win)
    end
    return
  end
  if item.kind == "symbol" then
    local symbol = item.symbol
    local target = state.source_win
    close()
    if target and vim.api.nvim_win_is_valid(target) then vim.api.nvim_set_current_win(target) end
    vim.api.nvim_set_current_buf(state.source)
    vim.api.nvim_win_set_cursor(0, { symbol.line, 0 })
    vim.cmd("normal! zz")
  end
end

local function collapse_parent()
  local item = state.rows[vim.api.nvim_win_get_cursor(0)[1]]
  if item and item.kind == "directory" and state.expanded[item.path] then
    state.expanded[item.path] = false
    render()
  end
end

local function lsp_symbols(items, depth, out)
  for _, item in ipairs(items or {}) do
    local range = item.selectionRange or item.range or (item.location and item.location.range)
    if range and range.start then
      local symbol = {
        name = item.name,
        kind = lsp_kinds[item.kind] or "Function",
        depth = depth,
        line = range.start.line + 1,
        end_line = (range["end"] and range["end"].line or range.start.line) + 1,
      }
      out[#out + 1] = symbol
      lsp_symbols(item.children, depth + 1, out)
    end
  end
end

local function parse_with_treesitter()
  state.parsed = {}
  local ok, parser = pcall(vim.treesitter.get_parser, state.source)
  if ok and parser then
    local tree = parser:parse()[1]
    collect_symbols(tree:root(), 0, state.parsed)
  end
  if #state.parsed == 0 then
    state.parsed = fallback_symbols()
  end
  state.git_lines = git_ranges()
  render()
end

local function parse()
  state.root = project_root()
  state.request_id = state.request_id + 1
  local request_id = state.request_id
  local clients = vim.lsp.get_clients({
    bufnr = state.source,
    method = "textDocument/documentSymbol",
  })
  if #clients == 0 then
    parse_with_treesitter()
    return
  end

  clients[1].request("textDocument/documentSymbol", {
    textDocument = { uri = vim.uri_from_bufnr(state.source) },
  }, function(err, result)
    if request_id ~= state.request_id then return end
    if err or not result then return parse_with_treesitter() end
    vim.schedule(function()
      if request_id ~= state.request_id or not state.win or not vim.api.nvim_win_is_valid(state.win) then return end
      state.parsed = {}
      lsp_symbols(result, 0, state.parsed)
      state.git_lines = git_ranges()
      render()
    end)
  end, state.source)
end

function M.open()
  state.source = vim.api.nvim_get_current_buf()
  state.source_win = vim.api.nvim_get_current_win()
  state.root = project_root()
  state.expanded[state.root] = true
  expand_source_path()
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    parse()
    return
  end
  state.buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.buf].bufhidden = "wipe"
  vim.bo[state.buf].filetype = "file-tree-aerial"
  vim.bo[state.buf].buftype = "nofile"
  vim.cmd(state.opts.position == "right" and "botright vsplit" or "topleft vsplit")
  state.win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_width(state.win, state.opts.width)
  vim.api.nvim_set_current_buf(state.buf)
  vim.wo[state.win].number = false
  vim.wo[state.win].relativenumber = false
  vim.wo[state.win].cursorline = true
  vim.api.nvim_buf_set_keymap(state.buf, "n", "<CR>", "", { callback = select_symbol, noremap = true, silent = true })
  vim.api.nvim_buf_set_keymap(state.buf, "n", "<Space>", "", { callback = select_symbol, noremap = true, silent = true })
  vim.api.nvim_buf_set_keymap(state.buf, "n", "h", "", { callback = collapse_parent, noremap = true, silent = true })
  vim.api.nvim_buf_set_keymap(state.buf, "n", "q", "", { callback = close, noremap = true, silent = true })
  parse()
end

function M.toggle()
  if state.win and vim.api.nvim_win_is_valid(state.win) then close() else M.open() end
end

function M.refresh()
  if state.win and vim.api.nvim_win_is_valid(state.win) then parse() end
end

function M.setup(opts)
  state.opts = vim.tbl_deep_extend("force", defaults, opts or {})
  local group = vim.api.nvim_create_augroup("FileTreeAerial", { clear = true })
  vim.api.nvim_create_autocmd({
    "BufEnter", "BufReadPost", "TextChanged", "TextChangedI",
    "BufWritePost", "FileChangedShellPost", "FocusGained",
  }, {
    group = group,
    callback = function(ev)
      -- Do not inspect transient buffers created by pickers, terminals, or other plugins.
      if not state.source or ev.buf ~= state.source then return end
      if state.win and vim.api.nvim_win_is_valid(state.win) then parse() end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      if state.win and tonumber(ev.match) == state.win then
        state.win, state.buf = nil, nil
      end
    end,
  })
  if state.opts.auto_open then
    vim.api.nvim_create_autocmd("VimEnter", { group = group, once = true, callback = M.open })
  end
end

return M
