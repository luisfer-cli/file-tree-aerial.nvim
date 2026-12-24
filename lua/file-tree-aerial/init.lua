local M = {}

local state = {
  buf = nil,
  win = nil,
  source = nil,
  symbols = {},
  git_lines = {},
  opts = {},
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

local function close()
  if state.win and vim.api.nvim_win_is_valid(state.win) then vim.api.nvim_win_close(state.win, true) end
  state.win, state.buf = nil, nil
end

local function select_symbol()
  local item = state.symbols[vim.api.nvim_win_get_cursor(0)[1]]
  if not item or not state.source or not vim.api.nvim_buf_is_valid(state.source) then return end
  close()
  vim.api.nvim_set_current_buf(state.source)
  vim.api.nvim_win_set_cursor(0, { item.line, 0 })
  vim.cmd("normal! zz")
end

local function render()
  if not state.buf or not vim.api.nvim_buf_is_valid(state.buf) then return end
  local lines = {}
  state.symbols = {}
  local file = vim.api.nvim_buf_get_name(state.source)
  lines[#lines + 1] = (state.opts.symbol_icons.File or "·") .. " " .. (file == "" and "[No Name]" or vim.fn.fnamemodify(file, ":t"))
  lines[#lines + 1] = ""

  for _, symbol in ipairs(state.parsed or {}) do
    local mark = is_git_modified(symbol) and " ●" or ""
    local indent = string.rep("  ", symbol.depth or 0)
    lines[#lines + 1] = indent .. (state.opts.symbol_icons[symbol.kind] or "·") .. " " .. symbol.name .. mark
    state.symbols[#lines] = symbol
  end
  if #lines == 2 then lines[#lines + 1] = "  (sin símbolos detectados)" end

  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(state.buf, -1, 0, -1)
  for row, symbol in pairs(state.symbols) do
    if is_git_modified(symbol) then
      vim.api.nvim_buf_add_highlight(state.buf, -1, "DiagnosticWarn", row - 1, 0, -1)
    end
  end
end

local function parse()
  state.parsed = {}
  local ok, parser = pcall(vim.treesitter.get_parser, state.source)
  if ok and parser then
    local tree = parser:parse()[1]
    collect_symbols(tree:root(), 0, state.parsed)
  else
    state.parsed = fallback_symbols()
  end
  state.git_lines = git_ranges()
  render()
end

function M.open()
  state.source = vim.api.nvim_get_current_buf()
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
