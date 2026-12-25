---@brief
--- Linter applier.
---
--- Fills nvim-lint only when the filetype has no linter entry. With override
--- enabled by the plan, it replaces the entry and records the previous value
--- so revert can restore it exactly. It also creates a trigger autocmd when no
--- other nvim-lint trigger is present, so linting works with zero options.
---
--- nvim-lint only accepts a plain list per filetype. Two open projects can need
--- different linters, so the entry follows the buffer that is entered or written.

local Registry = require("mimic.registry")
local State = require("mimic.apply.state")

local M = {}

local function load_lint(env)
  local module = env.loaded("lint")
  if module ~= nil then
    return module
  end
  local ok, required = pcall(env.require_module, "lint")
  if not ok or type(required) ~= "table" then
    return nil
  end
  return required
end

---Point a filetype entry at one buffer's linters.
---
---Without a choice for the buffer, the entry goes back to what it was. An entry
---someone else replaced is left alone.
local function point(edit, map, bufnr)
  if not vim.deep_equal(map[edit.ft], edit.value) then
    return
  end
  local choice = edit.choices[bufnr]
  if choice ~= nil then
    map[edit.ft] = vim.deepcopy(choice)
  else
    map[edit.ft] = edit.previous
  end
  edit.value = vim.deepcopy(map[edit.ft])
end

---Make nvim-lint use a buffer's own linters for its filetype.
---
---@param bufnr integer
---@param env table Injectable Neovim access.
function M.sync(bufnr, env)
  local edit = State.lint_edit(vim.bo[bufnr].filetype)
  local lint = env.loaded("lint")
  if edit and lint and type(lint.linters_by_ft) == "table" then
    point(edit, lint.linters_by_ft, bufnr)
  end
end

---Apply the lint category of a plan.
---
---@param entry table plan.categories.lint
---@param context table Detection context.
---@param env table Injectable Neovim access.
---@return table|nil
function M.apply(entry, context, env)
  local filetype = context.filetype
  local edit = State.lint_edit(filetype)
  if not entry or (entry.action ~= "select" and entry.action ~= "override") then
    if edit then
      edit.choices[context.bufnr] = nil
      M.sync(vim.api.nvim_get_current_buf(), env)
    end
    return nil
  end

  local lint = load_lint(env)
  if lint == nil then
    State.add_deferred({ category = "lint", owner = entry.owner, reason = "nvim-lint not available" })
    return { category = "lint", owner = entry.owner, status = "deferred", reason = "nvim-lint not available" }
  end

  local map = lint.linters_by_ft
  if type(map) ~= "table" then
    State.add_deferred({ category = "lint", owner = entry.owner, reason = "nvim-lint is not set up" })
    return { category = "lint", owner = entry.owner, status = "deferred", reason = "nvim-lint is not set up" }
  end

  local tool = Registry.tool(entry.owner)
  local binding = tool and tool.categories.lint
  if binding == nil then
    return { category = "lint", owner = entry.owner, status = "skipped", reason = "unknown lint binding" }
  end

  local current = map[filetype]
  local owned = edit ~= nil and vim.deep_equal(current, edit.value)
  if not owned and entry.action == "select" and type(current) == "table" and #current > 0 then
    return { category = "lint", owner = entry.owner, status = "skipped", reason = "linters already set" }
  end

  local names = { binding.linter }
  local choices = edit and edit.choices or {}
  if owned and vim.deep_equal(choices[context.bufnr], names) then
    return { category = "lint", owner = entry.owner, status = "skipped", reason = "already applied by mimic" }
  end

  local patched = M.patch_definition(binding, env)
  choices[context.bufnr] = names
  if not owned then
    edit = { ft = filetype, previous = current, choices = choices, value = vim.deepcopy(current) }
    State.upsert_lint_edit(edit)
  end
  edit.replaced = entry.previous and { owner = entry.previous.owner, label = entry.previous.label } or nil
  edit.patched = patched
  point(edit, map, vim.api.nvim_get_current_buf())

  if patched then
    return {
      category = "lint",
      owner = entry.owner,
      status = "applied",
      linters = names,
      replaced = entry.previous,
      patched = patched,
    }
  end

  return { category = "lint", owner = entry.owner, status = "applied", linters = names, replaced = entry.previous }
end

---Tolerate a linter's expected nonzero exit codes.
---
---Some linters exit nonzero under normal conditions. For example cargo
---clippy exits 101 whenever the crate fails to build, which is a normal
---editing state. nvim-lint warns on any nonzero exit unless the definition
---sets `ignore_exitcode`. When the binding asks for it, mimic writes that
---field into the loaded definition, but never over a value the user already
---set. The write is recorded so revert restores the previous value.
---
---@param binding table lint binding from the registry
---@param env table injectable Neovim access
---@return table|nil patch summary, or nil when the binding does not ask
function M.patch_definition(binding, env)
  if binding.ignore_exitcode ~= true then
    return nil
  end

  local name = binding.linter
  local lint = load_lint(env)
  if lint == nil or type(lint.linters) ~= "table" then
    return { name = name, field = "ignore_exitcode", status = "skipped", reason = "definition not available" }
  end

  local definition = lint.linters[name]
  if type(definition) ~= "table" then
    return { name = name, field = "ignore_exitcode", status = "skipped", reason = "definition not found" }
  end

  for _, edit in ipairs(State.def_edits()) do
    if edit.name == name and edit.field == "ignore_exitcode" then
      return { name = name, field = "ignore_exitcode", status = "applied" }
    end
  end
  if definition.ignore_exitcode ~= nil then
    return { name = name, field = "ignore_exitcode", status = "kept", reason = "user config" }
  end

  definition.ignore_exitcode = true
  State.upsert_def_edit({ name = name, field = "ignore_exitcode", previous = nil })
  return { name = name, field = "ignore_exitcode", status = "applied" }
end

---Create a lint trigger when no nvim-lint trigger exists.
---
---@param env table Injectable Neovim access.
---@return boolean created
function M.ensure_trigger(env)
  if State.trigger_created() then
    return false
  end
  if env.has_augroup("nvim-lint") then
    return false
  end
  env.create_lint_trigger()
  State.set_trigger(true)
  return true
end

return M
