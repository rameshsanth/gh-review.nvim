-- Enclosing function labels for the per-window diff winbars.

local M = {}

local parser_cache = {}
local windows = {}
local augroup

local SUPPORTED_LANGUAGES = {
  c = true,
  cpp = true,
  python = true,
}

local function normalize(text)
  return (text or ""):gsub("\r", ""):gsub("\n", " "):gsub("%s+", " "):match("^%s*(.-)%s*$")
end

local function language_for_buffer(bufnr, path)
  local highlighters = vim.treesitter.highlighter and vim.treesitter.highlighter.active
  local highlighter = highlighters and highlighters[bufnr]
  if highlighter and highlighter.tree then
    return highlighter.tree:lang()
  end

  local filetype = vim.bo[bufnr].filetype
  if filetype == "" and path and path ~= "" then
    filetype = vim.filetype.match({ filename = path }) or ""
  end
  if filetype == "" then
    filetype = vim.bo[bufnr].syntax
  end
  if not filetype or filetype == "" then
    return nil
  end
  return vim.treesitter.language.get_lang(filetype) or filetype
end

local function parser_for(bufnr, path)
  local lang = language_for_buffer(bufnr, path)
  if not lang or not SUPPORTED_LANGUAGES[lang] then
    return nil, lang
  end

  local highlighters = vim.treesitter.highlighter and vim.treesitter.highlighter.active
  local highlighter = highlighters and highlighters[bufnr]
  if highlighter and highlighter.tree and highlighter.tree:lang() == lang then
    parser_cache[bufnr] = { lang = lang, parser = highlighter.tree }
    return highlighter.tree, lang
  end

  local cached = parser_cache[bufnr]
  if cached and cached.lang == lang then
    return cached.parser, lang
  end

  local ok, parser = pcall(vim.treesitter.get_parser, bufnr, lang)
  if not ok or not parser then
    parser_cache[bufnr] = { lang = lang, parser = false }
    return nil, lang
  end

  parser_cache[bufnr] = { lang = lang, parser = parser }
  return parser, lang
end

local function function_label(bufnr, node, lang)
  local text
  if lang == "c" or lang == "cpp" then
    local declarators = node:field("declarator")
    if declarators and declarators[1] then
      text = vim.treesitter.get_node_text(declarators[1], bufnr)
    end
  end

  if not text then
    local body_nodes = node:field("body")
    local body = body_nodes and body_nodes[1]
    local start_row, start_col = node:start()
    local end_row, end_col
    if body then
      end_row, end_col = body:start()
    else
      _, _, end_row, end_col = node:range()
    end
    local lines = vim.api.nvim_buf_get_text(bufnr, start_row, start_col, end_row, end_col, {})
    text = table.concat(lines, " ")
  end

  return normalize(text)
end

-- Return the display label and source range for the function containing row/col.
-- parse() is incremental and reuses the current tree when the buffer is unchanged.
function M.find(bufnr, path, row, col)
  if not vim.api.nvim_buf_is_valid(bufnr) or vim.api.nvim_buf_line_count(bufnr) == 0 then
    return nil
  end

  local parser, lang = parser_for(bufnr, path)
  if not parser then return nil end

  local ok, trees = pcall(parser.parse, parser)
  if not ok or not trees or not trees[1] then return nil end

  local root = trees[1]:root()
  local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
  local start_col = math.max(0, math.min(col or 0, #line))
  local end_col = math.min(start_col + 1, #line)
  local node

  local ok_node, result = pcall(root.named_descendant_for_range, root, row, start_col, row, end_col)
  if ok_node then node = result end
  if not node and start_col > 0 then
    ok_node, result = pcall(root.named_descendant_for_range, root, row, start_col - 1, row, start_col)
    if ok_node then node = result end
  end

  while node do
    if node:type() == "function_definition" then
      local label = function_label(bufnr, node, lang)
      local start_row, _, end_row = node:range()
      if label ~= "" then
        return label, start_row, end_row
      end
      return nil
    end
    node = node:parent()
  end

  return nil
end

local function truncate(text, max_width)
  if vim.fn.strdisplaywidth(text) <= max_width then return text end
  if max_width <= 1 then return "…" end

  local chars = vim.fn.strchars(text)
  while chars > 1 and vim.fn.strdisplaywidth(vim.fn.strcharpart(text, 0, chars) .. "…") > max_width do
    chars = chars - 1
  end
  return vim.fn.strcharpart(text, 0, chars) .. "…"
end

local function render(winid, entry)
  if not vim.api.nvim_win_is_valid(winid) then return end
  local label = entry.label
  if label and label ~= "" then
    local room = vim.api.nvim_win_get_width(winid) - vim.fn.strdisplaywidth(entry.base_winbar) - 3
    label = truncate(label, math.max(8, math.min(64, room)))
    label = label:gsub("%%", "%%%%")
    vim.wo[winid].winbar = entry.base_winbar .. " · " .. label
  else
    vim.wo[winid].winbar = entry.base_winbar
  end
end

local function update(winid)
  local entry = windows[winid]
  if not entry or not vim.api.nvim_win_is_valid(winid) then return end

  local bufnr = vim.api.nvim_win_get_buf(winid)
  if entry.bufnr ~= bufnr then
    entry.bufnr = bufnr
    entry.label = nil
    entry.start_row = nil
    entry.end_row = nil
    entry.last_row = nil
    entry.changedtick = vim.api.nvim_buf_get_changedtick(bufnr)
  end

  local changedtick = vim.api.nvim_buf_get_changedtick(bufnr)
  if entry.changedtick ~= changedtick then
    entry.label = nil
    entry.start_row = nil
    entry.end_row = nil
    entry.last_row = nil
    entry.changedtick = changedtick
  end

  local cursor = vim.api.nvim_win_get_cursor(winid)
  local row, col = cursor[1] - 1, cursor[2]
  if entry.last_row ~= row then
    if entry.start_row and row >= entry.start_row and row < entry.end_row then
      entry.last_row = row
    else
      entry.label, entry.start_row, entry.end_row = M.find(bufnr, entry.path, row, col)
      entry.last_row = row
    end
  end

  render(winid, entry)
end

local function drop_window(winid)
  windows[winid] = nil
  if not next(windows) then
    parser_cache = {}
    if augroup then
      pcall(vim.api.nvim_del_augroup_by_id, augroup)
      augroup = nil
    end
  end
end

local function install_autocmds()
  if augroup then return end
  augroup = vim.api.nvim_create_augroup("gh_review_function_context", { clear = true })
  vim.api.nvim_create_autocmd({ "CursorMoved", "WinEnter" }, {
    group = augroup,
    callback = function()
      update(vim.api.nvim_get_current_win())
    end,
  })
  vim.api.nvim_create_autocmd("WinResized", {
    group = augroup,
    callback = function()
      for winid in pairs(windows) do
        update(winid)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = augroup,
    callback = function(ev)
      M.invalidate(ev.buf)
      update(vim.api.nvim_get_current_win())
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = augroup,
    callback = function(ev)
      parser_cache[ev.buf] = nil
      for winid, entry in pairs(windows) do
        if entry.bufnr == ev.buf then
          entry.label = nil
          entry.start_row = nil
          entry.end_row = nil
          entry.last_row = nil
          render(winid, entry)
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = augroup,
    callback = function(ev)
      drop_window(tonumber(ev.match))
    end,
  })
end

function M.attach(winid, bufnr, path, base_winbar, original_winbar)
  if not vim.api.nvim_win_is_valid(winid) then return end
  windows[winid] = {
    bufnr = bufnr,
    path = path,
    base_winbar = base_winbar,
    original_winbar = original_winbar or "",
    changedtick = vim.api.nvim_buf_get_changedtick(bufnr),
  }
  install_autocmds()
  update(winid)
end

function M.invalidate(bufnr)
  for _, entry in pairs(windows) do
    if entry.bufnr == bufnr then
      entry.label = nil
      entry.start_row = nil
      entry.end_row = nil
      entry.last_row = nil
      entry.changedtick = nil
    end
  end
end

-- Restore the window option and release all review-specific parser/cache state.
function M.clear()
  for winid, entry in pairs(windows) do
    if vim.api.nvim_win_is_valid(winid) then
      vim.wo[winid].winbar = entry.original_winbar
    end
  end
  windows = {}
  parser_cache = {}
  if augroup then
    pcall(vim.api.nvim_del_augroup_by_id, augroup)
    augroup = nil
  end
end

return M
