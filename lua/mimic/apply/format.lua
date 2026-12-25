---@brief
--- Formatter applier.
---
--- Fills conform only when the filetype has no formatter entry. With override
--- enabled by the plan, it replaces the entry and records the previous value
--- so revert can restore it exactly. When the resolver owns formatting through
--- an LSP, it writes the LSP fallback instead of an external formatter.
---
--- The entry it writes is a function, because two open projects can need
--- different formatters for the same filetype.

local Registry = require("mimic.registry")
local State = require("mimic.apply.state")

local M = {}

local function load_conform(env)
  local module = env.loaded("conform")
  if module ~= nil then
    return module
  end
  local ok, required = pcall(env.require_module, "conform")
  if not ok or type(required) ~= "table" then
    return nil
  end
  return required
end

local function unset(value)
  return value == nil or (type(value) == "table" and next(value) == nil)
end

---Build the conform entry that answers with each buffer's own choice.
---
---A buffer without one gets what conform would have used without mimic: the
---previous entry, or the "_" fallback. conform's injected formatter asks about
---code blocks with the host buffer, which has another filetype; those get any
---choice made for this filetype.
local function per_buffer(map, filetype, choices, previous)
  return function(bufnr)
    local value = choices[bufnr]
    if value == nil and vim.bo[bufnr].filetype ~= filetype then
      value = select(2, next(choices))
    end
    if value == nil then
      value = unset(previous) and map["_"] or previous
    end
    if type(value) == "function" then
      value = value(bufnr)
    end
    return value or {}
  end
end

---Apply the format category of a plan.
---
---@param entry table plan.categories.format
---@param context table Detection context.
---@param env table Injectable Neovim access.
---@return table|nil
function M.apply(entry, context, env)
  local filetype = context.filetype
  local edit = State.format_edit(filetype)
  if not entry or (entry.action ~= "select" and entry.action ~= "override") then
    if edit then
      edit.choices[context.bufnr] = nil
    end
    return nil
  end

  local conform = load_conform(env)
  if conform == nil then
    State.add_deferred({ category = "format", owner = entry.owner, reason = "conform not available" })
    return { category = "format", owner = entry.owner, status = "deferred", reason = "conform not available" }
  end

  local map = conform.formatters_by_ft
  if type(map) ~= "table" then
    State.add_deferred({ category = "format", owner = entry.owner, reason = "conform is not set up" })
    return { category = "format", owner = entry.owner, status = "deferred", reason = "conform is not set up" }
  end

  local current = map[filetype]
  local owned = edit ~= nil and current == edit.value
  if not owned and entry.action == "select" and not unset(current) then
    return { category = "format", owner = entry.owner, status = "skipped", reason = "formatters already set" }
  end

  local value
  if entry.mechanism == "lsp" then
    value = { lsp_format = "fallback" }
  else
    local tool = Registry.tool(entry.owner)
    local binding = tool and tool.categories.format
    if binding == nil then
      return { category = "format", owner = entry.owner, status = "skipped", reason = "unknown format binding" }
    end
    value = env.deepcopy(binding.formatters)
  end

  local choices = edit and edit.choices or {}
  if owned and vim.deep_equal(choices[context.bufnr], value) then
    return { category = "format", owner = entry.owner, status = "skipped", reason = "already applied by mimic" }
  end

  choices[context.bufnr] = value
  if not owned then
    edit = { ft = filetype, previous = current, choices = choices, value = per_buffer(map, filetype, choices, current) }
    State.upsert_format_edit(edit)
    map[filetype] = edit.value
  end
  edit.replaced = entry.previous and { owner = entry.previous.owner, label = entry.previous.label } or nil

  return {
    category = "format",
    owner = entry.owner,
    status = "applied",
    formatters = value,
    replaced = entry.previous,
  }
end

return M
