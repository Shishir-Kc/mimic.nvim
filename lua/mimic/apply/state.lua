---@brief
--- Ownership ledger for the applier.
---
--- Records exactly what mimic changed so revert can undo only that. Everything
--- here is plain Lua and can be inspected or reset without Neovim APIs, which
--- keeps the applier testable.

local M = {}

local state

local function fresh()
  return {
    clients = {},
    format_edits = {},
    lint_edits = {},
    def_edits = {},
    completion_edits = {},
    deferred = {},
    skipped = {},
    trigger = false,
  }
end

function M.reset()
  state = fresh()
end

M.reset()

---@param entry { id: integer, name: string, owner: string }
function M.add_client(entry)
  state.clients[#state.clients + 1] = entry
end

---@return { id: integer, name: string, owner: string }[]
function M.clients()
  return state.clients
end

---A formatter or linter entry mimic wrote for a filetype.
---
---conform and nvim-lint keep one entry per filetype, but projects differ, so
---the choice is stored per buffer. A buffer without a choice gets `previous`.
---@class mimic.FiletypeEdit
---@field ft string
---@field previous any Value to restore on revert.
---@field value any Value mimic wrote, to notice when someone else replaced it.
---@field choices table<integer, table> Selected value per buffer.
---@field replaced table|nil
---@field patched table|nil

local function find_edit(edits, filetype)
  for index, edit in ipairs(edits) do
    if edit.ft == filetype then
      return edit, index
    end
  end
  return nil, #edits + 1
end

local function upsert_edit(edits, entry)
  local _, index = find_edit(edits, entry.ft)
  edits[index] = entry
end

---@param entry mimic.FiletypeEdit
function M.upsert_format_edit(entry)
  upsert_edit(state.format_edits, entry)
end

---@return mimic.FiletypeEdit[]
function M.format_edits()
  return state.format_edits
end

---@param filetype string
---@return mimic.FiletypeEdit|nil
function M.format_edit(filetype)
  return (find_edit(state.format_edits, filetype))
end

---@param entry mimic.FiletypeEdit
function M.upsert_lint_edit(entry)
  upsert_edit(state.lint_edits, entry)
end

---@return mimic.FiletypeEdit[]
function M.lint_edits()
  return state.lint_edits
end

---@param filetype string
---@return mimic.FiletypeEdit|nil
function M.lint_edit(filetype)
  return (find_edit(state.lint_edits, filetype))
end

---Record a linter-definition field mimic set.
---
---Definition edits cover the loaded nvim-lint linter table, for example a
---clippy definition that must tolerate cargo's expected nonzero exit codes.
---Revert restores the exact previous field value.
---
---@param entry { name: string, field: string, previous: any }
function M.upsert_def_edit(entry)
  for index, edit in ipairs(state.def_edits) do
    if edit.name == entry.name and edit.field == entry.field then
      state.def_edits[index] = entry
      return
    end
  end
  state.def_edits[#state.def_edits + 1] = entry
end

---Return the linter-definition fields mimic set.
---
---@return { name: string, field: string, previous: any }[]
function M.def_edits()
  return state.def_edits
end

---Record builtin completion mimic enabled.
---
---Completion enablement is per client id and buffer number so revert can turn
---off exactly what mimic turned on. The same pair is recorded only once.
---
---@param entry { client_id: integer, bufnr: integer, autotrigger: boolean }
function M.upsert_completion_edit(entry)
  for index, edit in ipairs(state.completion_edits) do
    if edit.client_id == entry.client_id and edit.bufnr == entry.bufnr then
      state.completion_edits[index] = entry
      return
    end
  end
  state.completion_edits[#state.completion_edits + 1] = entry
end

---@return { client_id: integer, bufnr: integer, autotrigger: boolean }[]
function M.completion_edits()
  return state.completion_edits
end

-- Apply and attach run once per buffer, so the same decision recurs.
local function add_unique(list, entry)
  for _, item in ipairs(list) do
    if item.category == entry.category and item.owner == entry.owner and item.reason == entry.reason then
      return
    end
  end
  list[#list + 1] = entry
end

---@param entry { category: string, owner: string, reason: string }
function M.add_deferred(entry)
  add_unique(state.deferred, entry)
end

---@return { category: string, owner: string, reason: string }[]
function M.deferred()
  return state.deferred
end

---@param entry { category: string, owner: string, reason: string }
function M.add_skipped(entry)
  add_unique(state.skipped, entry)
end

---@return { category: string, owner: string, reason: string }[]
function M.skipped()
  return state.skipped
end

---@param value boolean
function M.set_trigger(value)
  state.trigger = value == true
end

---@return boolean
function M.trigger_created()
  return state.trigger
end

---Return a copy of the ledger for status and health output.
---
---@return table
function M.snapshot()
  return vim.deepcopy(state)
end

return M
