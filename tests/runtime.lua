local t = dofile("tests/helpers.lua")
local before_require = #vim.api.nvim_get_autocmds({})
local runtime = require("toolchain.runtime")
assert(#vim.api.nvim_get_autocmds({}) == before_require, "Requiring runtime must be inert")

t.test("requiring runtime is inert and setup supplies parser aliases without upstream modules", function()
  assert(not package.loaded["nvim-treesitter"])
  vim.treesitter.query.list_predicates()
  vim.treesitter.language.get_lang("lua")
  local before = #vim.api.nvim_get_autocmds({})
  runtime.setup()
  for filetype, language in pairs({
    tex = "latex",
    bib = "bibtex",
    sh = "bash",
    javascriptreact = "javascript",
    typescriptreact = "tsx",
    verilog = "systemverilog",
  }) do
    t.eq(vim.treesitter.language.get_lang(filetype), language)
  end
  t.eq(#vim.api.nvim_get_autocmds({}), before)
  assert(not package.loaded["nvim-treesitter"])
end)

t.test("explicit user mappings survive defaults and can be overridden deliberately", function()
  vim.treesitter.language.register("custom_tex", "tex")
  runtime.setup()
  t.eq(vim.treesitter.language.get_lang("tex"), "custom_tex")
  runtime.setup({ filetypes = { tex = "latex" } })
  t.eq(vim.treesitter.language.get_lang("tex"), "latex")
  runtime.setup({ filetypes = false })
  t.eq(vim.treesitter.language.get_lang("tex"), "latex")
  assert(not pcall(runtime.setup, { filetypes = { tex = true } }))
end)

t.test("kind predicates and their native negations evaluate real syntax trees", function()
  runtime.setup()
  local source = "local one = 1\nlocal two = 2"
  local tree = vim.treesitter.get_string_parser(source, "lua"):parse()[1]
  for _, predicate in ipairs({ "kind-eq?", "any-kind-eq?", "not-kind-eq?", "not-any-kind-eq?" }) do
    local query = vim.treesitter.query.parse("lua", "((_) @item (#" .. predicate .. ' @item "identifier"))')
    local count = 0
    for _, node in query:iter_captures(tree:root(), source, 0, -1) do
      count = count + 1
      t.eq(node:type() == "identifier", not predicate:match("^not%-"))
    end
    assert(count > 0)
  end
end)

t.test("quantified predicates preserve all/any and absent-capture semantics", function()
  local add, list = vim.treesitter.query.add_predicate, vim.treesitter.query.list_predicates
  local handlers = {}
  vim.treesitter.query.list_predicates = function()
    return {}
  end
  vim.treesitter.query.add_predicate = function(name, fn)
    handlers[name] = fn
  end
  runtime.setup({ filetypes = false })
  vim.treesitter.query.add_predicate, vim.treesitter.query.list_predicates = add, list
  local function node(kind)
    return {
      type = function()
        return kind
      end,
    }
  end
  local match = { [1] = { node("identifier"), node("number") } }
  local predicate = { "kind-eq?", 1, "identifier" }
  assert(not handlers["kind-eq?"](match, nil, nil, predicate))
  assert(handlers["any-kind-eq?"](match, nil, nil, predicate))
  predicate[4] = "number"
  assert(handlers["kind-eq?"](match, nil, nil, predicate))
  assert(handlers["kind-eq?"]({}, nil, nil, predicate))
  assert(handlers["any-kind-eq?"]({ [1] = {} }, nil, nil, predicate))
end)

t.test("repeated setup leaves existing predicate providers installed", function()
  local add, calls = vim.treesitter.query.add_predicate, 0
  vim.treesitter.query.add_predicate = function(...)
    calls = calls + 1
    return add(...)
  end
  runtime.setup()
  runtime.setup()
  vim.treesitter.query.add_predicate = add
  t.eq(calls, 0)
end)

t.test("invalid runtime options do not replace the previous parser store", function()
  local tc = require("toolchain")
  local util = require("toolchain.parser_util")
  local directory = vim.fs.normalize(vim.fn.stdpath("state") .. "/runtime-options")
  vim.fn.mkdir(directory .. "/current", "p")
  util.write_json(directory .. "/current/lua.json", { version = "abcd-1-2" })
  tc.setup({ log_file = false, parsers = { install_dir = directory } })
  assert(not pcall(tc.setup, { parsers = { install_dir = directory .. "-invalid", filetypes = { tex = true } } }))
  t.eq(require("toolchain.parsers").info("lua").current, directory .. "/versions/lua/abcd-1-2")
end)

t.test("parser activation batches runtime paths and preserves immutable precedence", function()
  local parsers = require("toolchain.parsers")
  local util = require("toolchain.parser_util")
  local root = vim.fs.normalize(vim.fn.stdpath("state") .. "/activation,fixture")
  local original = vim.o.runtimepath
  local paths = {}
  for _, language in ipairs({ "alpha", "beta", "zeta" }) do
    local version = "aaaaaaaa-1-1"
    local path = root .. "/versions/" .. language .. "/" .. version
    paths[language] = path
    vim.fn.mkdir(path, "p")
    vim.fn.mkdir(root .. "/current", "p")
    util.write_json(root .. "/current/" .. language .. ".json", { version = version })
    util.write_json(path .. "/receipt.json", { language = language, parser = {} })
  end
  vim.o.runtimepath = paths.beta:gsub(",", "\\,") .. "," .. original
  local existing = vim.api.nvim_list_runtime_paths()
  parsers.setup({ install_dir = root })
  local set, writes = vim.api.nvim_set_option_value, 0
  vim.api.nvim_set_option_value = function(name, ...)
    if name == "runtimepath" then
      writes = writes + 1
    end
    return set(name, ...)
  end
  local list_paths = vim.api.nvim_list_runtime_paths
  vim.api.nvim_list_runtime_paths = function()
    error("activation must not stat unrelated runtime directories")
  end
  parsers.activate()
  vim.api.nvim_list_runtime_paths = list_paths
  local expected = { paths.alpha, paths.zeta }
  vim.list_extend(expected, existing)
  t.eq(vim.api.nvim_list_runtime_paths(), expected)
  t.eq(writes, 1)
  parsers.activate()
  t.eq(writes, 1)
  t.eq(vim.api.nvim_list_runtime_paths(), expected)
  vim.api.nvim_set_option_value = set
  vim.o.runtimepath = original
  parsers.setup()
end)

t.test("activation metadata avoids receipt decoding and falls back on stale or old pointers", function()
  local parsers, util = require("toolchain.parsers"), require("toolchain.parser_util")
  local root = vim.fs.normalize(vim.fn.stdpath("state") .. "/activation-metadata")
  local original = vim.o.runtimepath
  local names = { "meta_healthy", "meta_changed", "meta_legacy", "meta_invalid", "meta_queries" }
  local version, roots = "aaaaaaaa-1-1", {}
  vim.fn.mkdir(root .. "/current", "p")
  for _, name in ipairs(names) do
    local path = root .. "/versions/" .. name .. "/" .. version
    roots[name] = path
    vim.fn.mkdir(path, "p")
    util.write_json(
      path .. "/receipt.json",
      { schema = 1, language = name, parser = name ~= "meta_queries" and {} or nil }
    )
    util.write_json(root .. "/current/" .. name .. ".json", { version = version })
  end
  parsers.setup({ install_dir = root, filetypes = false })
  t.eq(parsers.refresh_activation(), { updated = #names, unchanged = 0 })
  t.eq(parsers.refresh_activation(), { updated = 0, unchanged = #names })
  for _, name in ipairs(names) do
    t.eq(util.json(root .. "/current/" .. name .. ".json").version, version)
  end
  local release = util.lock(root .. "/locks/meta_healthy.lock")
  assert(not pcall(parsers.refresh_activation))
  release()
  util.write_json(root .. "/current/meta_legacy.json", { version = version })
  local invalid = util.json(root .. "/current/meta_invalid.json")
  invalid.receipt = false
  util.write_json(root .. "/current/meta_invalid.json", invalid)
  util.write_json(roots.meta_changed .. "/receipt.json", { schema = 1, language = "wrong_language", parser = {} })
  local json, reads = util.json, {}
  util.json = function(path)
    reads[path] = (reads[path] or 0) + 1
    return json(path)
  end
  local ok, err = pcall(parsers.activate)
  util.json = json
  assert(ok, err)
  t.eq(reads[roots.meta_healthy .. "/receipt.json"], nil)
  t.eq(reads[roots.meta_queries .. "/receipt.json"], nil)
  for _, name in ipairs({ "meta_changed", "meta_legacy", "meta_invalid" }) do
    t.eq(reads[roots[name] .. "/receipt.json"], 1)
  end
  local paths = vim.api.nvim_list_runtime_paths()
  assert(vim.list_contains(paths, roots.meta_healthy))
  assert(vim.list_contains(paths, roots.meta_legacy))
  assert(vim.list_contains(paths, roots.meta_invalid))
  assert(not vim.list_contains(paths, roots.meta_changed))
  assert(not vim.list_contains(paths, roots.meta_queries))
  assert(not pcall(parsers.refresh_activation), "invalid receipts must not be republished")
  assert(vim.fn.filereadable(root .. "/locks/meta_changed.lock") == 0, "refresh errors must release the lock")
  t.eq(util.json(root .. "/current/meta_changed.json").version, version)
  vim.o.runtimepath = original
  parsers.setup()
end)

t.test("indexed parser activation keeps receipt validation and avoids pointer reads", function()
  local parsers, util = require("toolchain.parsers"), require("toolchain.parser_util")
  local root = vim.fs.normalize(vim.fn.stdpath("state") .. "/indexed-parsers")
  local original = vim.o.runtimepath
  local roots = {}
  vim.fn.mkdir(root .. "/current", "p")
  for _, name in ipairs({ "indexed_good", "indexed_changed" }) do
    local path = root .. "/versions/" .. name .. "/aaaa-1-1"
    roots[name] = path
    vim.fn.mkdir(path, "p")
    util.write_json(path .. "/receipt.json", { schema = 1, language = name, parser = {} })
    util.write_json(root .. "/current/" .. name .. ".json", { version = "aaaa-1-1" })
  end
  parsers.setup({ install_dir = root, filetypes = false })
  parsers.refresh_activation()
  util.write_json(roots.indexed_changed .. "/receipt.json", { schema = 1, language = "wrong", parser = {} })
  local json, reads = util.json, {}
  util.json = function(path)
    assert(not path:find("/current/", 1, true), "Indexed activation read a pointer JSON")
    reads[path] = true
    return json(path)
  end
  local ok, err = pcall(parsers.activate)
  util.json = json
  assert(ok, err)
  assert(not reads[roots.indexed_good .. "/receipt.json"])
  assert(reads[roots.indexed_changed .. "/receipt.json"])
  local paths = vim.api.nvim_list_runtime_paths()
  assert(vim.list_contains(paths, roots.indexed_good) and not vim.list_contains(paths, roots.indexed_changed))
  vim.o.runtimepath = original
  parsers.setup()
end)
t.done()
