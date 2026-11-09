vim.opt.rtp:prepend(vim.fn.getcwd())
local registry = require("toolchain.user_command")
local function exercise(buffer)
  local function command()
    return (buffer and vim.api.nvim_buf_get_commands(buffer, {}) or vim.api.nvim_get_commands({})).OwnedCommandFixture
  end
  local calls = 0
  local stale = registry.create("OwnedCommandFixture", function(args)
    assert(args.bang and args.args == "two words")
    calls = calls + 1
  end, { nargs = "?", bang = true, desc = "same description" }, buffer)
  vim.cmd("OwnedCommandFixture! two words")
  assert(calls == 1)
  local cleanup = registry.create("OwnedCommandFixture", function()
    calls = calls + 10
  end, { desc = "same description" }, buffer)
  stale()
  vim.cmd("OwnedCommandFixture")
  assert(calls == 11)
  local create = vim.api.nvim_create_user_command
  if buffer then
    create = function(...)
      vim.api.nvim_buf_create_user_command(buffer, ...)
    end
  end
  create("OwnedCommandFixture", function() end, { desc = "same description" })
  local user = command()
  local ok, err = pcall(registry.create, "OwnedCommandFixture", function() end, { force = true }, buffer)
  assert(not ok and tostring(err):find("Command already exists", 1, true))
  cleanup()
  registry.delete("OwnedCommandFixture", buffer)
  assert(vim.deep_equal(user, command()))
  if buffer then
    vim.api.nvim_buf_del_user_command(buffer, "OwnedCommandFixture")
  else
    vim.api.nvim_del_user_command("OwnedCommandFixture")
  end
end
exercise(nil)
exercise(vim.api.nvim_get_current_buf())

local calls, snapshots = 0, 0
local definitions = {
  {
    name = "OwnedBatchOne",
    callback = function(args)
      assert(args.bang and args.args == "two words")
      calls = calls + 1
    end,
    opts = { nargs = "?", bang = true },
  },
  {
    name = "OwnedBatchTwo",
    callback = function()
      calls = calls + 10
    end,
  },
}
local get_commands = vim.api.nvim_get_commands
vim.api.nvim_get_commands = function(...)
  snapshots = snapshots + 1
  return get_commands(...)
end
registry.create_many(definitions)
vim.api.nvim_get_commands = get_commands
assert(snapshots == 2, "Batch registration must take only two command snapshots")
vim.cmd("OwnedBatchOne! two words")
vim.cmd("OwnedBatchTwo")
assert(calls == 11)
local stale = registry.create("OwnedBatchTwo", function()
  error("stale command")
end)
registry.create_many(definitions)
stale()
vim.cmd("OwnedBatchTwo")
assert(calls == 21)

vim.api.nvim_create_user_command("OwnedBatchTwo", function() end, {})
local before = get_commands({})
assert(not pcall(registry.create_many, definitions))
assert(vim.deep_equal(before, get_commands({})), "A batch conflict changed another command")
registry.delete("OwnedBatchOne")
registry.delete("OwnedBatchTwo")
assert(vim.fn.exists(":OwnedBatchOne") == 0 and vim.fn.exists(":OwnedBatchTwo") == 2)
vim.api.nvim_del_user_command("OwnedBatchTwo")

assert(not pcall(registry.create_many, {
  { name = "OwnedBatchPartial", callback = function() end },
  { name = "invalid_command_name", callback = function() end },
}))
registry.delete("OwnedBatchPartial")
assert(vim.fn.exists(":OwnedBatchPartial") == 0, "Partial batch lost command ownership")
print("Command ownership: global/local scope, arguments, reload, conflict and stale cleanup passed")
