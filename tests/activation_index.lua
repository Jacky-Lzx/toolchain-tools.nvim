local t = dofile("tests/helpers.lua")
local index, util, uv = require("toolchain.activation_index"), require("toolchain.parser_util"), vim.uv
local store = vim.fn.stdpath("state") .. "/activation index,中文"
local directory = store .. "/current"
local function pointer(name, version, atomic)
  local path = directory .. "/" .. name .. ".json"
  util.write_json(atomic and path .. ".tmp" or path, { version = version or "aaaa-1-1" })
  if atomic then
    assert(uv.fs_rename(path .. ".tmp", path))
  end
end
local function refresh()
  return index.refresh(store, "tool")
end

t.test("missing indexes remain read-only and refreshed snapshots avoid pointer JSON reads", function()
  assert(not index.read(store, "tool") and vim.fn.isdirectory(store) == 0)
  vim.fn.mkdir(directory, "p")
  pointer("alpha")
  pointer("beta")
  t.eq(refresh(), { entries = 2 })
  local json, reads = util.json, 0
  util.json = function(path)
    assert(not path:find("/current/", 1, true), "Fast activation read an individual pointer")
    reads = reads + 1
    return json(path)
  end
  local result = index.read(store, "tool")
  util.json = json
  t.eq(result, { alpha = { version = "aaaa-1-1" }, beta = { version = "aaaa-1-1" } })
  t.eq(reads, 1)
end)

t.test("in-place edits and atomic replacement, addition and removal invalidate snapshots", function()
  local path = directory .. "/alpha.json"
  local before = uv.fs_stat(path)
  pointer("alpha", "bbbb-2-2")
  -- Restoring mtime must not hide an in-place edit; ctime is also checked.
  assert(uv.fs_utime(path, before.atime.sec, before.mtime.sec + before.mtime.nsec / 1e9))
  assert(not index.read(store, "tool"))
  refresh()
  pointer("alpha", "cccc-3-3", true)
  assert(not index.read(store, "tool"))
  refresh()
  pointer("gamma")
  assert(not index.read(store, "tool"))
  refresh()
  assert(uv.fs_unlink(directory .. "/gamma.json"))
  assert(not index.read(store, "tool"))
  refresh()
  assert(index.read(store, "tool").alpha.version == "cccc-3-3")
end)

t.test("malformed, incomplete and incompatible indexes fall back without writes", function()
  local path = store .. "/activation.json"
  local healthy = util.json(path)
  for _, mutate in ipairs({
    function(value)
      value.schema = 99
    end,
    function(value)
      value.kind = "parser"
    end,
    function(value)
      value.entries.alpha = nil
    end,
    function(value)
      value.entries.alpha.pointer.version = "../../outside"
    end,
    function(value)
      value.entries["../outside"] = value.entries.alpha
    end,
    function(value)
      value.entries.alpha.stamp = false
    end,
  }) do
    local value = vim.deepcopy(healthy)
    mutate(value)
    util.write_json(path, value)
    assert(not index.read(store, "tool"))
  end
  vim.fn.writefile({ "broken JSON" }, path)
  assert(not index.read(store, "tool"))
  t.eq(util.read(path), "broken JSON\n")
  refresh()
end)

t.test("a pointer publication during a read cannot validate an older snapshot", function()
  local stat, visits = uv.fs_stat, 0
  uv.fs_stat = function(path, ...)
    if path == directory then
      visits = visits + 1
      if visits == 2 then
        pointer("alpha", "dddd-4-4", true)
      end
    end
    return stat(path, ...)
  end
  local ok, value = pcall(index.read, store, "tool")
  uv.fs_stat = stat
  assert(ok and not value)
  refresh()
end)

t.test("concurrent writers and publication failure preserve the prior index and release locks", function()
  local bytes = util.read(store .. "/activation.json")
  local release = util.lock(store .. "/locks/activation-index.lock")
  assert(not pcall(refresh))
  release()
  t.eq(util.read(store .. "/activation.json"), bytes)
  local rename = uv.fs_rename
  uv.fs_rename = function()
    return nil, "fixture index publication failure"
  end
  local ok = pcall(refresh)
  uv.fs_rename = rename
  assert(not ok)
  t.eq(util.read(store .. "/activation.json"), bytes)
  assert(not uv.fs_lstat(store .. "/locks/activation-index.lock"))
  for name in vim.fs.dir(store) do
    assert(not name:match("^%.activation%-"), "Failed refresh leaked a temporary index")
  end
  refresh()
end)

t.test("pointer changes during rebuilding cannot publish an inconsistent index", function()
  local bytes = util.read(store .. "/activation.json")
  local json, changed = util.json, false
  util.json = function(path)
    local result = json(path)
    if not changed and path:find("/current/", 1, true) then
      changed = true
      pointer("alpha", "eeee-5-5", true)
    end
    return result
  end
  local ok = pcall(refresh)
  util.json = json
  assert(not ok and changed)
  t.eq(util.read(store .. "/activation.json"), bytes)
  assert(not index.read(store, "tool"))
  refresh()
end)

t.test("parser names and empty stores have valid, isolated snapshots", function()
  assert(not index.read(store, "parser"))
  index.refresh(store, "parser")
  assert(index.read(store, "parser").alpha)
  assert(uv.fs_unlink(directory .. "/alpha.json"))
  assert(uv.fs_unlink(directory .. "/beta.json"))
  t.eq(index.refresh(store, "parser"), { entries = 0 })
  t.eq(index.read(store, "parser"), {})
end)
t.done()
