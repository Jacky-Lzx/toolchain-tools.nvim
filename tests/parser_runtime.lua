local t = dofile("tests/helpers.lua")
local runtime = require("toolchain.parser_runtime")
local parsers, util, uv = require("toolchain.parsers"), require("toolchain.parser_util"), vim.uv
local base = vim.fn.stdpath("state") .. "/runtime,中文 fixture"
local before = vim.o.runtimepath
local function fixture(language, version)
  local root = base .. "/versions/" .. language .. "/" .. version
  vim.fn.mkdir(root .. "/parser", "p")
  vim.fn.mkdir(root .. "/queries/" .. language, "p")
  vim.fn.writefile({ language .. version }, root .. "/parser/" .. language .. ".so")
  vim.fn.writefile({ "; " .. version }, root .. "/queries/" .. language .. "/highlights.scm")
  util.write_json(root .. "/receipt.json", { schema = 1, language = language, parser = {} })
  vim.fn.mkdir(base .. "/current", "p")
  util.write_json(base .. "/current/" .. language .. ".json", { version = version })
  return root
end
local alpha, beta = fixture("runtime_alpha", "aaaa-1-1"), fixture("runtime_beta", "bbbb-1-1")
local roots = { alpha, beta }
local first

t.test("runtime views are atomic, reusable, and preserve native asset discovery order", function()
  first = runtime.build(base, roots)
  assert(first.created and first.languages == 2)
  t.eq(runtime.build(base, roots), { directory = first.directory, languages = 2, created = false })
  local function discovered(paths, pattern)
    vim.o.runtimepath = table.concat(
      vim.tbl_map(function(path)
        return vim.fn.escape(path, ",\\")
      end, paths),
      ","
    )
    return vim.tbl_map(function(path)
      return uv.fs_realpath(path)
    end, vim.api.nvim_get_runtime_file(pattern, true))
  end
  for _, pattern in ipairs({ "parser/*", "queries/*/*.scm" }) do
    t.eq(discovered({ first.directory }, pattern), discovered(roots, pattern))
  end
  vim.o.runtimepath = before
end)

t.test("activation reads existing views without creating or rebuilding files", function()
  parsers.setup({ install_dir = base, filetypes = false })
  local mkdir, symlink = vim.fn.mkdir, uv.fs_symlink
  vim.fn.mkdir, uv.fs_symlink =
    function()
      error("startup wrote directories")
    end, function()
      error("startup linked files")
    end
  parsers.activate()
  vim.fn.mkdir, uv.fs_symlink = mkdir, symlink
  local paths = vim.api.nvim_list_runtime_paths()
  assert(vim.list_contains(paths, first.directory) and not vim.list_contains(paths, alpha))
  parsers.activate()
  t.eq(vim.api.nvim_list_runtime_paths(), paths)
end)

t.test("new views never change an existing session's parser or queries", function()
  local next_alpha = fixture("runtime_alpha", "cccc-1-1")
  local second = parsers.refresh_runtime()
  assert(second.created and second.directory ~= first.directory)
  parsers.setup({ install_dir = base, filetypes = false })
  parsers.activate()
  assert(not vim.list_contains(vim.api.nvim_list_runtime_paths(), second.directory))
  t.eq(uv.fs_realpath(first.directory .. "/parser/runtime_alpha.so"), alpha .. "/parser/runtime_alpha.so")
  t.eq(uv.fs_realpath(second.directory .. "/parser/runtime_alpha.so"), next_alpha .. "/parser/runtime_alpha.so")
  assert(util.read(first.directory .. "/queries/runtime_alpha/highlights.scm"):find("aaaa", 1, true))
end)

t.test("conflicts and publication failures preserve existing views and release locks", function()
  local conflicting = fixture("runtime_gamma", "dddd-1-1")
  vim.fn.writefile({ "collision" }, conflicting .. "/parser/runtime_alpha.so")
  assert(not pcall(runtime.build, base, { alpha, conflicting }))
  assert(uv.fs_unlink(base .. "/current/runtime_gamma.json"))
  assert(not uv.fs_lstat(base .. "/locks/parser-runtime.lock"))
  assert(runtime.find(base, roots) == first.directory)
  local rename = uv.fs_rename
  uv.fs_rename = function()
    return nil, "fixture publication failure"
  end
  local ok = pcall(runtime.build, base, { beta })
  uv.fs_rename = rename
  assert(not ok and not uv.fs_lstat(base .. "/locks/parser-runtime.lock"))
  for name in vim.fs.dir(base .. "/runtime") do
    assert(not name:match("^%.build%-"))
  end
end)

t.test("missing or malformed indexes fall back without modifying an existing view", function()
  local corrupt = runtime.build(base, { beta }).directory
  vim.fn.writefile({ "invalid JSON" }, corrupt .. "/index.json")
  assert(not runtime.find(base, { beta }))
  assert(not pcall(runtime.build, base, { beta }))
  t.eq(util.read(corrupt .. "/index.json"), "invalid JSON\n")
end)
t.test("invalid selected views activate individual versions without startup writes", function()
  local selected = parsers.refresh_runtime().directory
  vim.fn.writefile({ "broken index" }, selected .. "/index.json")
  vim.o.runtimepath = before
  package.loaded["toolchain.parsers"] = nil
  local fresh = require("toolchain.parsers")
  fresh.setup({ install_dir = base, filetypes = false })
  local mkdir = vim.fn.mkdir
  vim.fn.mkdir = function()
    error("fallback activation wrote files")
  end
  fresh.activate()
  vim.fn.mkdir = mkdir
  local paths = vim.api.nvim_list_runtime_paths()
  assert(vim.list_contains(paths, base .. "/versions/runtime_alpha/cccc-1-1"))
  assert(vim.list_contains(paths, beta) and not vim.list_contains(paths, selected))
end)
vim.o.runtimepath = before
parsers.setup()
t.done()
