-- Live client spec.
--
-- Run with:
--   NVIM_APPNAME=mimic-test nvim --headless -u tests/minimal_init.lua -l tests/live_spec.lua
--
-- Drives a real vim.lsp client against an in-process server through attach,
-- reload, reapply, and toggle. No external process is started.

local function eq(actual, expected, label)
  if actual ~= expected then
    error(("%s: expected %s, got %s"):format(label, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. "/bin", "p")
vim.fn.mkdir(dir .. "/lsp", "p")
vim.fn.mkdir(dir .. "/project", "p")
vim.fn.writefile({ "#!/bin/sh" }, dir .. "/bin/basedpyright-langserver")
vim.fn.setfperm(dir .. "/bin/basedpyright-langserver", "rwxr-xr-x")
vim.fn.writefile({}, dir .. "/project/pyproject.toml")
vim.env.PATH = dir .. "/bin:" .. vim.env.PATH

-- The definition comes from the runtimepath, the way nvim-lspconfig ships it.
-- Replies are delayed so a stopping client stays around for a while.
vim.fn.writefile(
  vim.split(
    [[
return {
  filetypes = { "python" },
  cmd = function(dispatchers)
    local closing, id = false, 0
    local function close()
      closing = true
      dispatchers.on_exit(0, 0)
    end
    return {
      request = function(method, _, callback)
        id = id + 1
        vim.defer_fn(function()
          callback(nil, method == "initialize" and { capabilities = { completionProvider = {} } } or nil)
        end, 20)
        return true, id
      end,
      notify = function(method)
        if method == "exit" then
          close()
        end
        return true
      end,
      is_closing = function()
        return closing
      end,
      terminate = close,
    }
  end,
}]],
    "\n"
  ),
  dir .. "/lsp/basedpyright.lua"
)
vim.opt.runtimepath:append(dir)
vim.cmd("filetype on")

local mimic = require("mimic")
local Apply = require("mimic.apply")

-- One live client, owned by mimic, with completion in both buffers.
local function expect_running(label)
  local clients
  local settled = vim.wait(3000, function()
    clients = vim.lsp.get_clients()
    return #clients == 1 and not clients[1]:is_stopped() and #Apply.state().completion_edits == 2
  end, 10)
  eq(settled, true, label .. ": one client serves both buffers")
  eq(Apply.state().clients[1].id, clients[1].id, label .. ": mimic owns the client")
  return clients[1].id
end

mimic.setup({})
vim.cmd.edit(dir .. "/project/a.py")
vim.cmd.edit(dir .. "/project/b.py")
local first = expect_running("open")

mimic.reload()
local second = expect_running("reload")
eq(second ~= first, true, "reload starts a new client")

-- The path :Mimic install takes after a download.
Apply.reapply(mimic.config)
expect_running("reapply")

mimic.toggle()
mimic.toggle()
expect_running("toggle off and on")

mimic.toggle()
eq(
  vim.wait(3000, function()
    return #vim.lsp.get_clients() == 0
  end, 10),
  true,
  "toggle off stops the client"
)

vim.fn.delete(dir, "rf")
print("mimic live spec: ok")
