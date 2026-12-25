---@brief
--- Headless driver for install.sh --tools.
---
--- Runs the :Mimic install flow once per requested language with no project
--- open, so the packages are the ones mimic itself would propose. There is no
--- package list here on purpose: the registry and resolver own that choice.

local Config = require("mimic.config")
local Install = require("mimic.install")
local Mason = require("mimic.install.mason")

local M = {}

local order = { "python", "rust", "c", "java", "js" }
local groups = {
  python = { "python" },
  rust = { "rust" },
  c = { "c", "cpp" },
  java = { "java" },
  js = { "javascript", "typescript" },
}

local timeout_ms = 25 * 60 * 1000

---Install the default tools for a list of language groups.
---
---@param list string "all" or a comma separated subset of python,rust,c,java,js
---@param env table|nil Overrides passed to the installer, for tests.
---@return boolean ok False when a language is unknown, Mason is missing, or a package failed.
function M.run(list, env)
  env = vim.tbl_extend("keep", env or {}, {
    mason = Mason,
    notify = function(message)
      print(message)
    end,
  })

  local names = list == "all" and order or vim.split(list, "[,%s]+", { trimempty = true })
  local languages = {}
  for _, name in ipairs(names) do
    if not groups[name] then
      env.notify(("unknown language '%s' (use %s)"):format(name, table.concat(order, ",")))
      return false
    end
    vim.list_extend(languages, groups[name])
  end
  if #languages == 0 then
    env.notify(("no language given (use %s)"):format(table.concat(order, ",")))
    return false
  end

  -- Requiring a module makes lazy.nvim load its plugin, which puts it on the
  -- runtimepath where detection looks. nvim-jdtls is optional.
  local available, err = env.mason.available()
  if not available then
    env.notify("mason.nvim could not be loaded: " .. tostring(err))
    return false
  end
  pcall(require, "jdtls")

  local config = vim.deepcopy(require("mimic").config or Config.defaults)
  -- The shell flag is the explicit confirmation, and there is no UI to ask.
  config.install.mode = "auto"

  local deadline = vim.uv.now() + timeout_ms
  local ok = true
  for _, language in ipairs(languages) do
    local result
    local started = Install.start(
      config,
      vim.tbl_extend("force", env, {
        detect = function()
          return require("mimic.detect").context("", {
            config = config,
            filetype = function()
              return language
            end,
          })
        end,
        on_complete = function(value)
          result = value
        end,
      })
    )
    if started then
      vim.wait(math.max(0, deadline - vim.uv.now()), function()
        return result ~= nil
      end, 100)
      if result == nil then
        env.notify("install interrupted or timed out for " .. language)
        return false
      end
      ok = ok and #result.failed == 0
    end
  end
  return ok
end

return M
