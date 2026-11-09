-- Optional snapshots of authoritative current/*.json pointers. Readers never
-- write; stale, incomplete or malformed snapshots fall back to normal scans.
local M = {}
local uv = vim.uv
local util = require("toolchain.parser_util")

local function stamp(stat)
  if not stat then
    return
  end
  return {
    size = stat.size,
    ino = stat.ino,
    dev = stat.dev,
    msec = stat.mtime.sec,
    mnsec = stat.mtime.nsec,
    csec = stat.ctime.sec,
    cnsec = stat.ctime.nsec,
  }
end

local function matches(stat, saved)
  return stat
    and type(saved) == "table"
    and stat.size == saved.size
    and stat.ino == saved.ino
    and stat.dev == saved.dev
    and stat.mtime.sec == saved.msec
    and stat.mtime.nsec == saved.mnsec
    and stat.ctime.sec == saved.csec
    and stat.ctime.nsec == saved.cnsec
end

local function valid(name, pointer, kind)
  return type(name) == "string"
    and name:match(kind == "parser" and "^[a-z][a-z0-9_]*$" or "^[%w_][%w_.+-]*$")
    and type(pointer) == "table"
    and type(pointer.version) == "string"
    and pointer.version:match("^[a-f0-9]+%-%d+%-%d+$")
end

function M.read(store, kind)
  local directory = store .. "/current"
  local before = uv.fs_stat(directory)
  local index = util.json(store .. "/activation.json")
  if
    type(index) ~= "table"
    or index.schema ~= 1
    or index.kind ~= kind
    or type(index.entries) ~= "table"
    or type(index.count) ~= "number"
    or not matches(before, index.directory)
  then
    return
  end
  local pointers, count = {}, 0
  for name, entry in pairs(index.entries) do
    if
      type(entry) ~= "table"
      or not valid(name, entry.pointer, kind)
      or not matches(uv.fs_stat(directory .. "/" .. name .. ".json"), entry.stamp)
    then
      return
    end
    pointers[name] = entry.pointer
    count = count + 1
  end
  -- Atomic pointer replacement changes the directory stamp. Individual file
  -- stamps also detect in-place edits, including restored modification times.
  if count == index.count and matches(uv.fs_stat(directory), index.directory) then
    return pointers
  end
end

-- Explicit maintenance and version changes only. Serializing index writers
-- avoids lost snapshots; pointer writers need no shared lock or startup I/O.
function M.refresh(store, kind)
  assert(kind == "parser" or kind == "tool", "Unknown activation index kind")
  local release = util.lock(store .. "/locks/activation-index.lock")
  local temporary = store .. string.format("/.activation-%d-%.0f.json", uv.os_getpid(), uv.hrtime())
  local ok, result = pcall(function()
    local directory = store .. "/current"
    local before = uv.fs_stat(directory)
    assert(before and before.type == "directory", "No current versions to index")
    local entries, count = {}, 0
    for file, filetype in vim.fs.dir(directory) do
      local name = file:match("^(.*)%.json$")
      if filetype == "file" and name then
        local path = directory .. "/" .. file
        local saved = stamp(uv.fs_stat(path))
        local pointer = util.json(path)
        assert(valid(name, pointer, kind), "Invalid activation pointer: " .. file)
        assert(matches(uv.fs_stat(path), saved), "Activation pointer changed; retry: " .. file)
        entries[name] = { stamp = saved, pointer = pointer }
        count = count + 1
      end
    end
    local saved = stamp(before)
    assert(matches(uv.fs_stat(directory), saved), "Current versions changed; retry indexing")
    util.write_json(temporary, { schema = 1, kind = kind, directory = saved, entries = entries, count = count })
    assert(uv.fs_rename(temporary, store .. "/activation.json"))
    return { entries = count }
  end)
  uv.fs_unlink(temporary)
  release()
  assert(ok, result)
  return result
end

return M
