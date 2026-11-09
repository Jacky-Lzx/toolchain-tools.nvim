vim.opt.rtp:prepend(vim.fn.getcwd())
local plugin = require("toolchain")
local root = vim.fn.tempname()
local options = {
  notify = false,
  requirements = {},
  parsers = { install_dir = root .. "/parsers" },
  tools = { install_dir = root .. "/tools", path = "skip" },
}
local caller = vim.deepcopy(options)
local parsers, tools = require("toolchain.parsers"), require("toolchain.tools")
local parser_resolve, tool_resolve = parsers.resolve, tools.resolve
local parser_resolutions, tool_resolutions = 0, 0
parsers.resolve = function(...)
  parser_resolutions = parser_resolutions + 1
  return parser_resolve(...)
end
tools.resolve = function(...)
  tool_resolutions = tool_resolutions + 1
  return tool_resolve(...)
end
plugin.setup(options)
parsers.resolve, tools.resolve = parser_resolve, tool_resolve
assert(parser_resolutions == 1 and tool_resolutions == 1, "setup resolved configuration more than once")
assert(vim.deep_equal(caller, options), "setup mutated caller configuration")
local commands = vim.api.nvim_get_commands({})
local handlers = vim.api.nvim_get_autocmds({})
assert(not pcall(plugin.setup, false), "setup(false) must reject an invalid configuration type")
assert(vim.deep_equal(commands, vim.api.nvim_get_commands({})), "Invalid setup replaced commands")
assert(vim.deep_equal(handlers, vim.api.nvim_get_autocmds({})), "Invalid setup replaced handlers")
plugin.setup(caller)
assert(#vim.api.nvim_get_autocmds({}) == #handlers, "Repeated setup duplicated automatic handlers")
print("toolchain-tools.nvim: setup input isolation, invalid configuration and registration lifetime passed")

local path = require("toolchain.parsers").info("lua").path
local handlers = vim.api.nvim_get_autocmds({})
assert(not pcall(plugin.setup, { parsers = { install_dir = root .. "/other" }, tools = { path = "invalid" } }))
assert(vim.deep_equal(handlers, vim.api.nvim_get_autocmds({})))
assert(require("toolchain.parsers").info("lua").path == path)
plugin.dispose()
plugin.dispose()
assert(vim.fn.exists(":Toolchain") == 0)
plugin.setup(caller)
plugin.dispose()
vim.fn.delete(root, "rf")
