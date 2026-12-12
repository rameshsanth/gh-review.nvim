-- Tests for Tree-sitter function context in diff winbars.

local site = vim.fn.stdpath("data") .. "/site"
local lazy_treesitter = vim.fn.stdpath("data") .. "/lazy/nvim-treesitter"
for _, root in ipairs({ site, lazy_treesitter }) do
  if vim.uv.fs_stat(root .. "/parser") then
    vim.opt.rtp:append(root)
  end
end

local h = require("test.helpers")
local config = require("gh_review.config")
local context = require("gh_review.function_context")

local function make_buffer(lines, filetype)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "hide"
  vim.bo[bufnr].filetype = filetype or ""
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  return bufnr
end

local function parser_available(lang)
  local bufnr = vim.api.nvim_create_buf(false, true)
  local ok, parser = pcall(vim.treesitter.get_parser, bufnr, lang)
  pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
  return ok and parser ~= nil
end

local CPP_AVAILABLE = parser_available("cpp")
local C_AVAILABLE = parser_available("c")
local PYTHON_AVAILABLE = parser_available("python")

if CPP_AVAILABLE then
  h.run_test("Function context: C++ qualified methods, constructors, destructors, and multiline declarations", function()
    local lines = {
      "Widget::Widget(",
      "    std::string name)",
      "    : name_(std::move(name)) {}",
      "",
      "Widget::~Widget() {",
      "  name_.clear();",
      "}",
      "",
      "std::vector<std::string> Widget::split(",
      "    const std::string& text,",
      "    const std::string& delimiter) const {",
      "  return {text, delimiter};",
      "}",
      "",
      "int outside() { return 0; }",
    }
    local bufnr = make_buffer(lines)
    local label = context.find(bufnr, "src/widget.cpp", 11, 4)
    h.assert_match("Widget::split", label)
    h.assert_match("const std::string& text", label)
    h.assert_match("std::string& delimiter", label)

    local ctor = context.find(bufnr, "src/widget.cpp", 2, 8)
    h.assert_match("Widget::Widget", ctor)
    local dtor = context.find(bufnr, "src/widget.cpp", 5, 3)
    h.assert_match("Widget::~Widget", dtor)
    local outside = context.find(bufnr, "src/widget.cpp", 14, 10)
    h.assert_match("outside", outside)
    h.assert_equal(nil, context.find(bufnr, "src/widget.cpp", 7, 0), "blank line is outside a function")
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
else
  h.run_test("Function context: missing C++ parser is handled", function()
    local bufnr = make_buffer({ "int f() { return 0; }" })
    h.assert_equal(nil, context.find(bufnr, "src/widget.cpp", 0, 5))
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
end

if C_AVAILABLE then
  h.run_test("Function context: C function declarator", function()
    local bufnr = make_buffer({
      "static int sum_values(",
      "    const int *values)",
      "{",
      "  return values[0];",
      "}",
    })
    local label = context.find(bufnr, "src/array.c", 3, 5)
    h.assert_match("sum_values", label)
    h.assert_match("values", label)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
end

if PYTHON_AVAILABLE then
  h.run_test("Function context: Python async and nested function context", function()
    local bufnr = make_buffer({
      "class Worker:",
      "    async def run(self, item: int) -> str:",
      "        def format_item(value):",
      "            return str(value)",
      "        return format_item(item)",
      "",
      "    def stop(self):",
      "        return None",
    })
    local nested = context.find(bufnr, "worker.py", 3, 20)
    h.assert_match("def format_item", nested)
    local outer = context.find(bufnr, "worker.py", 4, 8)
    h.assert_match("async def run", outer)
    local next_function = context.find(bufnr, "worker.py", 6, 10)
    h.assert_match("def stop", next_function)
    h.assert_equal(nil, context.find(bufnr, "worker.py", 5, 0), "class body blank line is outside a function")
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
else
  h.run_test("Function context: missing Python parser is handled", function()
    local bufnr = make_buffer({ "def f():", "    return 1" })
    h.assert_equal(nil, context.find(bufnr, "worker.py", 1, 5))
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
end

h.run_test("Function context: a no-filetype buffer uses its attached parser", function()
  if not CPP_AVAILABLE then return end
  local bufnr = make_buffer({ "int Attached::run() {", "  return 1;", "}" })
  vim.treesitter.start(bufnr, "cpp")
  vim.bo[bufnr].filetype = ""
  local label = context.find(bufnr, "", 1, 4)
  h.assert_match("Attached::run", label)
  vim.treesitter.stop(bufnr)
  vim.api.nvim_buf_delete(bufnr, { force = true })
end)

h.run_test("Function context: cursor movement updates each side independently and clear restores winbars", function()
  if not CPP_AVAILABLE then return end

  local base = make_buffer({ "int Base::first() {", "  return 1;", "}", "int Base::second() {", "  return 2;", "}" })
  local head = make_buffer({ "int Head::first() {", "  return 1;", "}", "int Head::changed() {", "  return 3;", "}" })
  local base_win = vim.api.nvim_open_win(base, true, {
    relative = "editor", row = 0, col = 0, width = 50, height = 8, style = "minimal",
  })
  local head_win = vim.api.nvim_open_win(head, true, {
    relative = "editor", row = 0, col = 55, width = 50, height = 8, style = "minimal",
  })
  vim.api.nvim_win_set_cursor(base_win, { 2, 4 })
  vim.api.nvim_win_set_cursor(head_win, { 2, 4 })
  context.attach(base_win, base, "widget.cpp", " PR #1 · widget.cpp · base (abc)", "base-original")
  context.attach(head_win, head, "widget.cpp", " PR #1 · widget.cpp · head (def)", "head-original")
  h.assert_match("Base::first", vim.wo[base_win].winbar)
  h.assert_match("Head::first", vim.wo[head_win].winbar)

  -- Native diff-mode hunk navigation emits CursorMoved and refreshes the
  -- context for the active side without changing the other side's context.
  vim.api.nvim_win_call(base_win, function() vim.cmd("diffthis") end)
  vim.api.nvim_win_call(head_win, function() vim.cmd("diffthis") end)
  vim.api.nvim_set_current_win(head_win)
  vim.api.nvim_win_set_cursor(head_win, { 2, 4 })
  vim.api.nvim_win_call(head_win, function() vim.cmd("normal! ]c") end)
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = head })
  h.assert_match("Head::changed", vim.wo[head_win].winbar)
  vim.api.nvim_win_call(head_win, function() vim.cmd("normal! [c") end)
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = head })
  h.assert_match("Head::first", vim.wo[head_win].winbar)
  vim.api.nvim_win_call(head_win, function() vim.cmd("normal! ]c") end)
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = head })
  h.assert_match("Head::changed", vim.wo[head_win].winbar)

  vim.api.nvim_set_current_win(base_win)
  vim.api.nvim_win_set_cursor(base_win, { 5, 4 })
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = base })
  h.assert_match("Base::second", vim.wo[base_win].winbar)
  vim.api.nvim_set_current_win(head_win)
  h.assert_match("Head::changed", vim.wo[head_win].winbar, "WinEnter restores this side's context")

  local replacement = make_buffer({ "int Head::replacement() {", "  return 4;", "}" })
  vim.api.nvim_win_set_buf(head_win, replacement)
  context.attach(head_win, replacement, "replacement.cpp", " PR #1 · replacement.cpp · head (def)", "head-original")
  h.assert_match("Head::rep", vim.wo[head_win].winbar, "narrow winbar truncates long context")

  vim.api.nvim_set_current_win(base_win)
  h.assert_match("Base::second", vim.wo[base_win].winbar)
  context.clear()
  h.assert_equal("base-original", vim.wo[base_win].winbar)
  h.assert_equal("head-original", vim.wo[head_win].winbar)
  vim.api.nvim_win_set_cursor(base_win, { 2, 4 })
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = base })
  h.assert_equal("base-original", vim.wo[base_win].winbar, "close removes cursor autocmds")
  vim.api.nvim_win_close(base_win, true)
  vim.api.nvim_win_close(head_win, true)
  vim.api.nvim_buf_delete(base, { force = true })
  vim.api.nvim_buf_delete(head, { force = true })
  vim.api.nvim_buf_delete(replacement, { force = true })
end)

h.run_test("Function context: declaration hidden in a closed fold is still found", function()
  if not CPP_AVAILABLE then return end
  local bufnr = make_buffer({
    "int Widget::sum(const std::vector<int>& values) {",
    "  int total = 0;",
    "  for (int value : values) total += value;",
    "  return total;",
    "}",
  })
  local winid = vim.api.nvim_open_win(bufnr, true, {
    relative = "editor", row = 0, col = 0, width = 40, height = 8, style = "minimal",
  })
  vim.wo[winid].foldmethod = "manual"
  vim.api.nvim_win_call(winid, function() vim.cmd("1,2fold") end)
  vim.api.nvim_win_set_cursor(winid, { 4, 4 })
  h.assert_true(vim.fn.foldclosed(1) ~= -1, "function declaration fold is closed")
  local label = context.find(bufnr, "widget.cpp", 3, 4)
  h.assert_match("Widget::sum", label)
  h.assert_true(vim.fn.foldclosed(1) ~= -1, "context lookup leaves the fold closed")
  context.clear()
  vim.api.nvim_win_close(winid, true)
  vim.api.nvim_buf_delete(bufnr, { force = true })
end)

h.run_test("Function context: unsupported language, empty buffer, and missing parser are safe", function()
  local bufnr = make_buffer({ "" }, "text")
  h.assert_equal(nil, context.find(bufnr, "notes.txt", 0, 0))
  vim.bo[bufnr].filetype = "gh_review_missing_parser"
  h.assert_equal(nil, context.find(bufnr, "unknown.gh_review_missing_parser", 0, 0))
  vim.api.nvim_buf_delete(bufnr, { force = true })
  local empty = make_buffer({})
  h.assert_equal(nil, context.find(empty, "empty.cpp", 0, 0))
  vim.api.nvim_buf_delete(empty, { force = true })
end)

h.run_test("Function context: missing supported parser is handled", function()
  local bufnr = make_buffer({ "int f() { return 0; }" })
  local get_parser = vim.treesitter.get_parser
  vim.treesitter.get_parser = function() return nil, "parser unavailable" end
  local ok, label = pcall(context.find, bufnr, "missing.cpp", 0, 5)
  vim.treesitter.get_parser = get_parser
  h.assert_true(ok, "missing parser does not throw")
  h.assert_equal(nil, label)
  vim.api.nvim_buf_delete(bufnr, { force = true })
end)

h.run_test("Function context: disabled option is accepted", function()
  config.reset()
  config.setup({ show_function_context = false })
  h.assert_false(config.options.show_function_context)
  config.reset()
end)

h.write_results("/tmp/gh_review_test_function_context.txt")
