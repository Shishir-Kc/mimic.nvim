-- Phase 6 applier integration check.
--
-- Run with conform.nvim and nvim-lint on the runtimepath:
--   NVIM_APPNAME=mimic-test nvim --headless -u tests/minimal_init.lua \
--     --cmd 'set runtimepath+=$HOME/.local/share/nvim/lazy/conform.nvim' \
--     --cmd 'set runtimepath+=$HOME/.local/share/nvim/lazy/nvim-lint' \
--     -l tests/apply_integration.lua
--
-- It uses the real conform and nvim-lint tables and verifies that mimic fills
-- and reverts them without starting any LSP client.

local function eq(actual, expected, label)
  if actual ~= expected then
    error(("%s: expected %s, got %s"):format(label, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local Apply = require("mimic.apply")
local Detect = require("mimic.detect")
local Resolve = require("mimic.resolve")
local State = require("mimic.apply.state")

local conform = require("conform")
local lint = require("lint")

-- conform entries mimic writes are functions of the buffer number.
local function written(conform, filetype, bufnr)
  local value = conform.formatters_by_ft[filetype]
  if type(value) == "function" then
    return value(bufnr or 1)
  end
  return value
end

State.reset()
conform.formatters_by_ft = {}
lint.linters_by_ft = {}

local context = {
  bufnr = 1,
  filetype = "python",
  language = "python",
  root = "/tmp/mimic-apply-integration",
}

local plan = {
  analyzed = true,
  categories = {
    lsp = { category = "lsp", action = "none", reason = "no available tool" },
    format = { category = "format", action = "select", owner = "ruff", mechanism = "external" },
    lint = { category = "lint", action = "select", owner = "ruff", mechanism = "external" },
  },
}

local clients_before = #vim.lsp.get_clients()
local result = Apply.apply(1, context, plan, nil)

eq(result.categories.format.status, "applied", "integration applies the formatter")
eq(written(conform, "python")[1], "ruff_fix", "integration writes ruff_fix")
eq(written(conform, "python")[2], "ruff_format", "integration writes ruff_format")
eq(result.categories.lint.status, "applied", "integration applies the linter")
eq(lint.linters_by_ft.python[1], "ruff", "integration writes ruff")
eq(#vim.lsp.get_clients(), clients_before, "integration starts no LSP clients")

local snapshot = Apply.state()
eq(#snapshot.clients, 0, "integration ledger has no clients")
eq(#snapshot.format_edits, 1, "integration records the format edit")
eq(#snapshot.lint_edits, 1, "integration records the lint edit")
eq(snapshot.trigger, true, "integration creates the lint trigger")

Apply.revert()
eq(conform.formatters_by_ft.python, nil, "integration reverts the formatter")
eq(lint.linters_by_ft.python, nil, "integration reverts the linter")
eq(#Apply.state().format_edits, 0, "integration ledger is reset")
eq(#vim.api.nvim_get_autocmds({ group = "mimic_lint" }), 0, "integration removes the lint trigger")

-- A scratch buffer is never applied.
local scratch = vim.api.nvim_create_buf(false, true)
local scratch_context = Detect.context(scratch)
local scratch_plan = Resolve.plan(scratch_context)
eq(Apply.apply(scratch, scratch_context, scratch_plan, nil), nil, "unsupported buffer is not applied")
pcall(vim.api.nvim_buf_delete, scratch, { force = true })

Apply.sweep(nil)
eq(#vim.lsp.get_clients(), clients_before, "sweep starts no LSP clients")

-- Two projects, one filetype: every buffer keeps its own tools, including when
-- :wall writes a hidden buffer under a lint autocmd that is not mimic's.
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local function open(name, formatter, linter)
  vim.cmd.edit(dir .. "/" .. name)
  vim.bo.filetype = "python"
  local bufnr = vim.api.nvim_get_current_buf()
  Apply.apply(bufnr, vim.tbl_extend("force", context, { bufnr = bufnr }), {
    analyzed = true,
    categories = {
      format = { category = "format", action = "select", owner = formatter, mechanism = "external" },
      lint = { category = "lint", action = "select", owner = linter, mechanism = "external" },
    },
  })
  return bufnr
end

local linted = {}
vim.api.nvim_create_autocmd("BufWritePost", {
  group = vim.api.nvim_create_augroup("nvim-lint", { clear = true }),
  callback = function(args)
    linted[args.buf] = lint._resolve_linter_by_ft("python")[1]
  end,
})

Apply.setup_autocmds()
vim.o.hidden = true
local one = open("one.py", "ruff", "ruff")
local two = open("two.py", "black", "flake8")
eq(conform.list_formatters_for_buffer(one)[1], "ruff_fix", "conform resolves the first buffer")
eq(conform.list_formatters_for_buffer(two)[1], "black", "conform resolves the second buffer")
eq(lint._resolve_linter_by_ft("python")[1], "flake8", "nvim-lint follows the entered buffer")

for _, bufnr in ipairs({ one, two }) do
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "x = 1" })
end
vim.cmd("silent wall")
eq(linted[one], "ruff", ":wall lints the hidden buffer with its own linter")
eq(linted[two], "flake8", ":wall lints the current buffer with its own linter")
vim.wait(50)
eq(lint._resolve_linter_by_ft("python")[1], "flake8", "the current buffer's linter is back after :wall")
vim.cmd.buffer(one)
eq(lint._resolve_linter_by_ft("python")[1], "ruff", "switching buffers switches the linter")

Apply.revert()
eq(conform.formatters_by_ft.python, nil, "revert removes the shared formatter entry")
eq(lint.linters_by_ft.python, nil, "revert removes the shared linter entry")
vim.fn.delete(dir, "rf")

print("mimic apply integration: ok")
